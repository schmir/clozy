//! Equality, hashing and printing of values.
const std = @import("std");
const v = @import("val.zig");
const L = @import("layout.zig");
const vec = @import("vec.zig");
const hamt = @import("hamt.zig");
const seq = @import("seq.zig");
const hset = @import("hset.zig");
const memory = @import("memory.zig");
const Value = v.Value;

fn mix(x: u64) u32 {
    var h = x *% 0x9E3779B97F4A7C15;
    h ^= h >> 32;
    return @truncate(h);
}

pub fn hash(x: Value) u32 {
    if (v.isFixnum(x)) return mix(x);
    if (!v.isObject(x)) return mix(x);
    return switch (v.kindOf(x)) {
        v.Kind.string => v.hashString(x),
        v.Kind.keyword, v.Kind.symbol => v.hashKeyword(x),
        v.Kind.vector, v.Kind.cons, v.Kind.vseq, v.Kind.empty_list => hashSequence(x),
        v.Kind.map => hashMap(x),
        v.Kind.set => hashMap(hset.members(x)) ^ 0x5e75e7,
        v.Kind.float => hashFloat(v.floatOf(x)),
        v.Kind.instance => hashInstance(x),
        else => mix(x),
    };
}

const Sorted = enum { none, map, set };

/// A sorted map or set of core.clj (ADR 0023): the type has the `tree` bit.
/// Field 1 is the comparator and field 2 is the root of a weight-balanced tree.
/// A node is a vector [key value left right size], and the empty tree is nil.
/// The code here walks the tree, so it needs no comparator.
fn sortedKind(x: Value) Sorted {
    if (!v.isObject(x) or v.kindOf(x) != v.Kind.instance) return .none;
    const flags = v.getNum(v.get(x, 0), 5);
    if (flags & L.Protocol.tree == 0) return .none;
    return if (flags & L.Protocol.map != 0) .map else .set;
}

inline fn nodeAt(node: Value, i: usize) Value {
    return vec.nth(node, i).?;
}

fn treeCount(root: Value) usize {
    return if (root == v.nil) 0 else @intCast(v.unfix(nodeAt(root, 4)));
}

/// The nodes of a tree in the order of the keys. The depth of a balanced tree
/// is small, so the stack is short.
const TreeIter = struct {
    stack: [128]Value = undefined,
    len: usize = 0,

    fn init(root: Value) TreeIter {
        var it: TreeIter = .{};
        it.pushLeft(root);
        return it;
    }

    fn pushLeft(it: *TreeIter, start: Value) void {
        var n = start;
        while (n != v.nil) : (n = nodeAt(n, 2)) {
            if (it.len == it.stack.len) @panic("sorted tree too deep");
            it.stack[it.len] = n;
            it.len += 1;
        }
    }

    fn next(it: *TreeIter) ?Value {
        if (it.len == 0) return null;
        it.len -= 1;
        const n = it.stack[it.len];
        it.pushLeft(nodeAt(n, 3));
        return n;
    }
};

/// The hash of a sorted map or set is the hash of the hash map or hash set
/// with the same items. Any other instance has the hash of its address.
fn hashInstance(x: Value) u32 {
    requireHashable(x);
    if (hasProtocolBit(x, L.Protocol.hash)) return (hash_hook orelse @import("err.zig").fatal("Unsupported: an IHash type is used while no program runs"))(x);
    const kind = sortedKind(x);
    if (kind == .none) return if (isUserMapOrSet(x)) hash(plainOf(x)) else mix(x);
    var acc: u32 = 7;
    var it = TreeIter.init(v.get(x, 2));
    while (it.next()) |n| addHash(&acc, nodeAt(n, 0), if (kind == .map) nodeAt(n, 1) else v.true_);
    return if (kind == .set) acc ^ 0x5e75e7 else acc;
}

/// Throw for an instance of a type with IEquiv and without IHash. Equal values
/// would get different hashes, so a map or a set would lose them. The small
/// maps do not hash, so they call this too, to fail at any size.
pub fn requireHashable(x: Value) void {
    if (hasProtocolBit(x, L.Protocol.equiv) and !hasProtocolBit(x, L.Protocol.hash)) @import("err.zig").fatal("Unsupported: a type with IEquiv needs IHash to be a key or a member");
}

/// a is a sorted map or set. b is equal to it when b is a map or set of the
/// same kind with the same items.
fn equalSorted(a: Value, kind: Sorted, b: Value) bool {
    const root = v.get(a, 2);
    const n = treeCount(root);
    const is_map = kind == .map;
    const other = sortedKind(b);
    if (other != .none) {
        if (other != kind) return false;
        const broot = v.get(b, 2);
        if (treeCount(broot) != n) return false;
        // The same order is the usual case, and it is fast.
        var same = true;
        var ia = TreeIter.init(root);
        var ib = TreeIter.init(broot);
        while (ia.next()) |na| {
            const nb = ib.next().?;
            if (!equal(nodeAt(na, 0), nodeAt(nb, 0)) or (is_map and !equal(nodeAt(na, 1), nodeAt(nb, 1)))) {
                same = false;
                break;
            }
        }
        if (same) return true;
        // Other orders: look for each item of a in b.
        var ja = TreeIter.init(root);
        while (ja.next()) |na| {
            var found = false;
            var jb = TreeIter.init(broot);
            while (jb.next()) |nb| {
                if (!equal(nodeAt(na, 0), nodeAt(nb, 0))) continue;
                found = !is_map or equal(nodeAt(na, 1), nodeAt(nb, 1));
                break;
            }
            if (!found) return false;
        }
        return true;
    }
    if (is_map and v.kindOf(b) == v.Kind.map) {
        if (hamt.count(b) != n) return false;
        var it = TreeIter.init(root);
        while (it.next()) |na| {
            const bv = hamt.get(b, nodeAt(na, 0)) orelse return false;
            if (!equal(nodeAt(na, 1), bv)) return false;
        }
        return true;
    }
    if (!is_map and v.kindOf(b) == v.Kind.set) {
        if (hset.count(b) != n) return false;
        var it = TreeIter.init(root);
        while (it.next()) |na| if (!hset.contains(b, nodeAt(na, 0))) return false;
        return true;
    }
    return false;
}

fn hashFloat(f: f64) u32 {
    // 0.0 and -0.0 are equal, so they have one hash.
    return mix(if (f == 0) 0 else @as(u64, @bitCast(f)));
}

fn hashSequence(x: Value) u32 {
    var h: u32 = 1;
    var s = seq.seqOf(x);
    while (s != v.nil) : (s = seq.next(s)) h = h *% 31 +% hash(seq.first(s));
    return h;
}

fn addHash(acc: *u32, key: Value, val: Value) void {
    acc.* +%= hash(key) ^ (hash(val) *% 3);
}

fn hashMap(x: Value) u32 {
    var acc: u32 = 7;
    hamt.forEach(x, &acc, addHash);
    return acc;
}

fn isSequential(x: Value) bool {
    return switch (v.kindOf(x)) {
        v.Kind.vector, v.Kind.cons, v.Kind.vseq, v.Kind.empty_list => true,
        else => false,
    };
}

/// Gives the map or set with the items of an instance of a map type or a set
/// type (ADR 0023). The VM sets it. The Zig code cannot call the methods of
/// such a type, so it asks the VM, which calls program code.
pub var plain_hook: ?*const fn (Value) Value = null;

/// The bits of IPersistentMap and IPersistentSet in the protocols of a type.
const map_or_set_protocols: usize = L.Protocol.map | L.Protocol.set;

/// An instance of a type with IPersistentMap or IPersistentSet, other than the
/// sorted collections, which the code here reads itself.
fn isUserMapOrSet(x: Value) bool {
    return v.isObject(x) and v.kindOf(x) == v.Kind.instance and v.getNum(v.get(x, 0), 5) & map_or_set_protocols != 0 and sortedKind(x) == .none;
}

/// The map with the items of x, when x is an instance of a map type (also a
/// sorted map). Otherwise null.
pub fn mapInstanceAsPlain(x: Value) ?Value {
    if (!v.isObject(x) or v.kindOf(x) != v.Kind.instance) return null;
    if (v.getNum(v.get(x, 0), 5) & L.Protocol.map == 0) return null;
    return plainOf(x);
}

fn plainOf(x: Value) Value {
    const f = plain_hook orelse @import("err.zig").fatal("Unsupported: a map or set type is used while no program runs");
    return f(x);
}

/// Compare two values for `=` when the type of the first one has the protocol
/// IEquiv. The VM sets it (ADR 0023).
pub var equiv_hook: ?*const fn (Value, Value) bool = null;
/// The hash of an instance of a type with the protocol IHash. The VM sets it.
pub var hash_hook: ?*const fn (Value) u32 = null;

/// The text of an instance of a type with the protocol IPrint, for the printer.
/// The VM sets it. It gives a string.
pub var print_hook: ?*const fn (Value, bool) Value = null;

/// The text of an instance of a type that has a toString method and no IPrint,
/// for the printer without `readable`. The VM sets it. It gives a string.
pub var to_string_hook: ?*const fn (Value) Value = null;

/// True when x is an instance of a type that has the protocol bit.
fn hasProtocolBit(x: Value, bit: usize) bool {
    return v.isObject(x) and v.kindOf(x) == v.Kind.instance and v.getNum(v.get(x, 0), 5) & bit != 0;
}

pub fn equal(a: Value, b: Value) bool {
    if (a == b) return !(v.isFloat(a) and std.math.isNan(v.floatOf(a)));
    if (hasProtocolBit(a, L.Protocol.equiv)) return (equiv_hook orelse @import("err.zig").fatal("Unsupported: an IEquiv type is used while no program runs"))(a, b);
    if (hasProtocolBit(b, L.Protocol.equiv)) return (equiv_hook orelse @import("err.zig").fatal("Unsupported: an IEquiv type is used while no program runs"))(b, a);
    if (v.isFixnum(a) or v.isFixnum(b) or !v.isObject(a) or !v.isObject(b)) return false;
    const ka = v.kindOf(a);
    const kb = v.kindOf(b);
    if (ka == v.Kind.instance or kb == v.Kind.instance) {
        if (isUserMapOrSet(a)) return equal(plainOf(a), b);
        if (isUserMapOrSet(b)) return equal(a, plainOf(b));
        const sa = sortedKind(a);
        if (sa != .none) return equalSorted(a, sa, b);
        const sb = sortedKind(b);
        if (sb != .none) return equalSorted(b, sb, a);
        return false;
    }
    if (ka == v.Kind.string and kb == v.Kind.string) return std.mem.eql(u8, v.stringBytes(a), v.stringBytes(b));
    if (ka == v.Kind.float and kb == v.Kind.float) return v.floatOf(a) == v.floatOf(b);
    if (ka == v.Kind.map and kb == v.Kind.map) return equalMaps(a, b);
    if (ka == v.Kind.set and kb == v.Kind.set) return equalMaps(hset.members(a), hset.members(b));
    if (isSequential(a) and isSequential(b)) {
        var x = seq.seqOf(a);
        var y = seq.seqOf(b);
        while (x != v.nil and y != v.nil) : ({
            x = seq.next(x);
            y = seq.next(y);
        }) {
            if (!equal(seq.first(x), seq.first(y))) return false;
        }
        return x == v.nil and y == v.nil;
    }
    return false;
}

const Same = struct { other: Value, ok: bool };

fn checkEntry(s: *Same, key: Value, val: Value) void {
    if (!s.ok) return;
    const found = hamt.get(s.other, key) orelse {
        s.ok = false;
        return;
    };
    if (!equal(found, val)) s.ok = false;
}

fn equalMaps(a: Value, b: Value) bool {
    if (hamt.count(a) != hamt.count(b)) return false;
    var s: Same = .{ .other = b, .ok = true };
    hamt.forEach(a, &s, checkEntry);
    return s.ok;
}

// Printing

pub const Out = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,
    /// Where the bytes go when the buffer is full: a function that takes them
    /// and the `ctx` of this Out. A sink must not use a global that a nested
    /// print can change, because a throw skips the code that restores it.
    sink: *const fn (?*anyopaque, []const u8) void,
    ctx: ?*anyopaque = null,

    pub fn put(o: *Out, bytes: []const u8) void {
        var rest = bytes;
        while (rest.len > 0) {
            if (o.len == o.buf.len) o.flush();
            const n = @min(rest.len, o.buf.len - o.len);
            @memcpy(o.buf[o.len..][0..n], rest[0..n]);
            o.len += n;
            rest = rest[n..];
        }
    }

    pub fn flush(o: *Out) void {
        if (o.len > 0) o.sink(o.ctx, o.buf[0..o.len]);
        o.len = 0;
    }
};

/// Writes a value. With `readable`, strings have quotes.
pub fn print(out: *Out, x: Value, readable: bool) void {
    if (v.isFixnum(x)) {
        var buf: [24]u8 = undefined;
        out.put(std.fmt.bufPrint(&buf, "{d}", .{v.unfix(x)}) catch "?");
    } else if (x == v.nil) {
        out.put("nil");
    } else if (x == v.true_) {
        out.put("true");
    } else if (x == v.false_) {
        out.put("false");
    } else switch (v.kindOf(x)) {
        v.Kind.float => printFloat(out, v.floatOf(x), readable),
        v.Kind.string => if (readable) printQuoted(out, v.stringBytes(x)) else out.put(v.stringBytes(x)),
        v.Kind.keyword => {
            out.put(":");
            out.put(v.keywordBytes(x));
        },
        v.Kind.symbol => out.put(v.keywordBytes(x)),
        v.Kind.function => out.put("#<fn>"),
        v.Kind.regex => {
            const text = v.stringBytes(v.get(x, 0));
            if (readable) out.put("#\"");
            out.put(text);
            if (readable) out.put("\"");
        },
        v.Kind.multifn => out.put("#<multifn>"),
        v.Kind.type_desc => {
            out.put("#<type ");
            out.put(v.stringBytes(v.get(x, 0)));
            out.put(">");
        },
        v.Kind.instance => {
            const name = v.stringBytes(v.get(v.get(x, 0), 0));
            if (hasProtocolBit(x, L.Protocol.print)) {
                const f = print_hook orelse @import("err.zig").fatal("Unsupported: an IPrint type is used while no program runs");
                out.put(v.stringBytes(f(x, readable)));
                return;
            }
            // The method toString of a type is for str, print and println.
            if (!readable and v.get(v.get(x, 0), 4) != v.nil) {
                const f = to_string_hook orelse @import("err.zig").fatal("Unsupported: a type with toString is used while no program runs");
                out.put(v.stringBytes(f(x)));
                return;
            }
            // The sorted collections of core.clj (ADR 0023): field 2 is the tree.
            const sorted = sortedKind(x);
            if (sorted != .none) {
                const is_map = sorted == .map;
                out.put(if (is_map) "{" else "#{");
                var it = TreeIter.init(v.get(x, 2));
                var first = true;
                while (it.next()) |n| {
                    if (!first) out.put(if (is_map) ", " else " ");
                    first = false;
                    print(out, nodeAt(n, 0), readable);
                    if (is_map) {
                        out.put(" ");
                        print(out, nodeAt(n, 1), readable);
                    }
                }
                out.put("}");
                return;
            }
            if (isUserMapOrSet(x)) return print(out, plainOf(x), readable);
            out.put("#<");
            out.put(name);
            out.put(">");
        },
        v.Kind.vector => {
            out.put("[");
            var i: usize = 0;
            while (i < vec.count(x)) : (i += 1) {
                if (i > 0) out.put(" ");
                print(out, vec.nth(x, i).?, readable);
            }
            out.put("]");
        },
        v.Kind.empty_list => out.put("()"),
        v.Kind.cons, v.Kind.vseq => {
            out.put("(");
            var s = seq.seqOf(x);
            var first = true;
            while (s != v.nil) : (s = seq.next(s)) {
                if (!first) out.put(" ");
                first = false;
                print(out, seq.first(s), readable);
            }
            out.put(")");
        },
        v.Kind.map => {
            out.put("{");
            var p: Printer = .{ .out = out, .readable = readable, .first = true };
            hamt.forEach(x, &p, printEntry);
            out.put("}");
        },
        v.Kind.set => {
            out.put("#{");
            var p: Printer = .{ .out = out, .readable = readable, .first = true };
            hset.forEach(x, &p, printMember);
            out.put("}");
        },
        else => out.put("#<?>"),
    }
}

const Printer = struct { out: *Out, readable: bool, first: bool };

fn printEntry(p: *Printer, key: Value, val: Value) void {
    if (!p.first) p.out.put(", ");
    p.first = false;
    print(p.out, key, p.readable);
    p.out.put(" ");
    print(p.out, val, p.readable);
}

/// Like Java: plain digits from 0.001 up to 10000000, else a mantissa and E.
/// A float always shows a point or an exponent, so it reads back as a float.
fn printFloat(out: *Out, f: f64, readable: bool) void {
    if (std.math.isNan(f)) return out.put(if (readable) "##NaN" else "NaN");
    if (std.math.isInf(f)) {
        if (readable) return out.put(if (f > 0) "##Inf" else "##-Inf");
        return out.put(if (f > 0) "Infinity" else "-Infinity");
    }
    var buf: [64]u8 = undefined;
    const a = @abs(f);
    if (a != 0 and (a >= 1e7 or a < 1e-3)) {
        const sci = std.fmt.float.render(&buf, f, .{ .mode = .scientific }) catch return out.put("?");
        const at = std.mem.indexOfScalar(u8, sci, 'e').?;
        out.put(sci[0..at]);
        if (std.mem.indexOfScalar(u8, sci[0..at], '.') == null) out.put(".0");
        out.put("E");
        out.put(sci[at + 1 ..]);
        return;
    }
    const plain = std.fmt.float.render(&buf, f, .{ .mode = .decimal }) catch return out.put("?");
    out.put(plain);
    if (std.mem.indexOfScalar(u8, plain, '.') == null) out.put(".0");
}

/// The text of a finite float, as `print` writes it.
pub fn printFloatTo(out: *Out, f: f64) void {
    printFloat(out, f, true);
}

fn printMember(p: *Printer, x: Value) void {
    if (!p.first) p.out.put(" ");
    p.first = false;
    print(p.out, x, p.readable);
}

fn printQuoted(out: *Out, bytes: []const u8) void {
    out.put("\"");
    for (bytes) |c| switch (c) {
        '"' => out.put("\\\""),
        '\\' => out.put("\\\\"),
        '\n' => out.put("\\n"),
        '\t' => out.put("\\t"),
        else => out.put(&.{c}),
    };
    out.put("\"");
}

/// The text of the values that renderToString makes. A nested call (from the
/// method of a type with IPrint) adds after the text of the outer call and then
/// cuts back to where it started.
var scratch: std.ArrayListUnmanaged(u8) = .empty;

fn scratchSink(_: ?*anyopaque, bytes: []const u8) void {
    scratch.appendSlice(std.heap.c_allocator, bytes) catch @import("err.zig").fatal("OutOfMemory");
}

fn renderInto(out: *Out, args: []const Value, readable: bool, sep: []const u8, skip_nil: bool) void {
    var first = true;
    for (args) |x| {
        if (skip_nil and x == v.nil) continue;
        if (!first) out.put(sep);
        first = false;
        print(out, x, readable);
    }
    out.flush();
}

/// The printed form of the values, with `sep` between them, as a new string.
/// The text is made once, because the method of a type with IPrint can have a
/// side effect or give another text each time.
pub fn renderToString(args: []const Value, readable: bool, sep: []const u8, skip_nil: bool) Value {
    const start = scratch.items.len;
    var writer: Out = .{ .sink = scratchSink };
    renderInto(&writer, args, readable, sep, skip_nil);
    const total = scratch.items.len - start;
    const str = v.newObject(v.Kind.string, 1 + (total + 7) / 8);
    v.set(str, 0, total);
    @memcpy(memory.ptr(@as(usize, @intCast(str)) + 16)[0..total], scratch.items[start..]);
    scratch.shrinkRetainingCapacity(start);
    return str;
}
