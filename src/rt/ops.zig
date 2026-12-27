//! Equality, hashing and printing of values.
const std = @import("std");
const v = @import("val.zig");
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

/// PersistentTreeMap and PersistentTreeSet of core.clj (ADR 0023). Their keys
/// are in the vector in field 2, and the values of a map in the vector in
/// field 3. The code here reads the vectors, so it needs no comparator.
fn sortedKind(x: Value) Sorted {
    if (!v.isObject(x) or v.kindOf(x) != v.Kind.instance) return .none;
    const name = v.stringBytes(v.get(v.get(x, 0), 0));
    if (std.mem.eql(u8, name, "PersistentTreeMap")) return .map;
    if (std.mem.eql(u8, name, "PersistentTreeSet")) return .set;
    return .none;
}

/// The hash of a sorted map or set is the hash of the hash map or hash set
/// with the same items. Any other instance has the hash of its address.
fn hashInstance(x: Value) u32 {
    const kind = sortedKind(x);
    if (kind == .none) return mix(x);
    const keys = v.get(x, 2);
    var acc: u32 = 7;
    var i: usize = 0;
    while (i < vec.count(keys)) : (i += 1) {
        const val = if (kind == .map) vec.nth(v.get(x, 3), i).? else v.true_;
        addHash(&acc, vec.nth(keys, i).?, val);
    }
    return if (kind == .set) acc ^ 0x5e75e7 else acc;
}

/// a is a sorted map or set. b is equal to it when b is a map or set of the
/// same kind with the same items.
fn equalSorted(a: Value, kind: Sorted, b: Value) bool {
    const keys = v.get(a, 2);
    const n = vec.count(keys);
    const is_map = kind == .map;
    const other = sortedKind(b);
    if (other != .none) {
        if (other != kind) return false;
        const bkeys = v.get(b, 2);
        if (vec.count(bkeys) != n) return false;
        // The same order is the usual case, and it is fast.
        var same = true;
        var i: usize = 0;
        while (i < n and same) : (i += 1) same = equal(vec.nth(keys, i).?, vec.nth(bkeys, i).?);
        if (same) {
            if (!is_map) return true;
            i = 0;
            while (i < n) : (i += 1) {
                if (!equal(vec.nth(v.get(a, 3), i).?, vec.nth(v.get(b, 3), i).?)) return false;
            }
            return true;
        }
        i = 0;
        while (i < n) : (i += 1) {
            var found = false;
            var j: usize = 0;
            while (j < n and !found) : (j += 1) {
                if (!equal(vec.nth(keys, i).?, vec.nth(bkeys, j).?)) continue;
                found = !is_map or equal(vec.nth(v.get(a, 3), i).?, vec.nth(v.get(b, 3), j).?);
            }
            if (!found) return false;
        }
        return true;
    }
    if (is_map and v.kindOf(b) == v.Kind.map) {
        if (hamt.count(b) != n) return false;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const bv = hamt.get(b, vec.nth(keys, i).?) orelse return false;
            if (!equal(vec.nth(v.get(a, 3), i).?, bv)) return false;
        }
        return true;
    }
    if (!is_map and v.kindOf(b) == v.Kind.set) {
        if (hset.count(b) != n) return false;
        var i: usize = 0;
        while (i < n) : (i += 1) if (!hset.contains(b, vec.nth(keys, i).?)) return false;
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

/// Set by `equal` when it meets an instance of another type that is a map or a
/// set (the type has IPersistentMap or IPersistentSet, ADR 0023). The Zig code
/// cannot call the methods of the type, so the answer false is not reliable. The VM
/// asks the core function %inst-equal-deep after a call of `=`.
pub var needs_deep: bool = false;

/// The bits of IPersistentMap and IPersistentSet in the protocols of a type.
const map_or_set_protocols: usize = (1 << 4) | (1 << 6);

fn isMapOrSetInstance(x: Value) bool {
    return v.kindOf(x) == v.Kind.instance and v.getNum(v.get(x, 0), 5) & map_or_set_protocols != 0;
}

pub fn equal(a: Value, b: Value) bool {
    if (a == b) return !(v.isFloat(a) and std.math.isNan(v.floatOf(a)));
    if (v.isFixnum(a) or v.isFixnum(b) or !v.isObject(a) or !v.isObject(b)) return false;
    const ka = v.kindOf(a);
    const kb = v.kindOf(b);
    if (ka == v.Kind.instance or kb == v.Kind.instance) {
        const sa = sortedKind(a);
        if (sa != .none) return equalSorted(a, sa, b);
        const sb = sortedKind(b);
        if (sb != .none) return equalSorted(b, sb, a);
        if (isMapOrSetInstance(a) or isMapOrSetInstance(b)) needs_deep = true;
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
    /// Where the bytes go when the buffer is full: a function that takes them.
    sink: *const fn ([]const u8) void,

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
        if (o.len > 0) o.sink(o.buf[0..o.len]);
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
            // The sorted collections of core.clj (ADR 0023): the keys, and the
            // values of a map, are in vectors, fields 1 and 2 (3 for the map).
            const is_map = std.mem.eql(u8, name, "PersistentTreeMap");
            if (is_map or std.mem.eql(u8, name, "PersistentTreeSet")) {
                const keys = v.get(x, 2);
                out.put(if (is_map) "{" else "#{");
                var i: usize = 0;
                while (i < vec.count(keys)) : (i += 1) {
                    if (i > 0) out.put(if (is_map) ", " else " ");
                    print(out, vec.nth(keys, i).?, readable);
                    if (is_map) {
                        out.put(" ");
                        print(out, vec.nth(v.get(x, 3), i).?, readable);
                    }
                }
                out.put("}");
                return;
            }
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

var sink_dest: ?[*]u8 = null;
var sink_len: usize = 0;

fn countSink(bytes: []const u8) void {
    sink_len += bytes.len;
}

fn copySink(bytes: []const u8) void {
    @memcpy(sink_dest.?[sink_len..][0..bytes.len], bytes);
    sink_len += bytes.len;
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
/// The text is made twice: the first time only to know its length.
pub fn renderToString(args: []const Value, readable: bool, sep: []const u8, skip_nil: bool) Value {
    sink_len = 0;
    var counter: Out = .{ .sink = countSink };
    renderInto(&counter, args, readable, sep, skip_nil);
    const total = sink_len;
    const str = v.newObject(v.Kind.string, 1 + (total + 7) / 8);
    v.set(str, 0, total);
    sink_dest = memory.ptr(@as(usize, @intCast(str)) + 16);
    sink_len = 0;
    var writer: Out = .{ .sink = copySink };
    renderInto(&writer, args, readable, sep, skip_nil);
    return str;
}
