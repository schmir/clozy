//! The functions of the string namespace, `format`, `parse-long`, `compare`
//! and a few others. They follow the functions of the first VM (strings.zig).
const std = @import("std");
const v = @import("val.zig");
const vec = @import("vec.zig");
const seq = @import("seq.zig");
const ops = @import("ops.zig");
const L = @import("layout.zig");
const err = @import("err.zig");
const utf8 = @import("utf8.zig");
const memory = @import("memory.zig");
const Value = v.Value;
const nil = v.nil;
const fatal = err.fatal;

const white_space = " \t\n\r\x0b\x0c";

/// A string that grows. It lives in the heap, and the collector frees what is not used.
pub const Buf = struct {
    obj: Value,
    cap: usize,
    len: usize = 0,

    pub fn init(cap_: usize) Buf {
        const cap = @max(cap_, 64);
        return .{ .obj = v.newObject(v.Kind.string, 1 + (cap + 7) / 8), .cap = cap };
    }

    fn ptr(b: *const Buf) [*]u8 {
        return memory.ptr(@as(usize, @intCast(b.obj)) + 16);
    }

    pub fn append(b: *Buf, bytes: []const u8) void {
        if (b.len + bytes.len > b.cap) {
            var cap = b.cap * 2;
            while (cap < b.len + bytes.len) cap *= 2;
            const bigger = v.newObject(v.Kind.string, 1 + (cap + 7) / 8);
            @memcpy(memory.ptr(@as(usize, @intCast(bigger)) + 16)[0..b.len], b.ptr()[0..b.len]);
            b.obj = bigger;
            b.cap = cap;
        }
        @memcpy(b.ptr()[b.len..][0..bytes.len], bytes);
        b.len += bytes.len;
    }

    pub fn appendN(b: *Buf, byte: u8, n: usize) void {
        for (0..n) |_| b.append(&.{byte});
    }

    pub fn finish(b: *Buf) Value {
        v.set(b.obj, 0, b.len);
        return b.obj;
    }
};

fn text(x: Value) []const u8 {
    if (!v.isKind(x, v.Kind.string)) fatal("TypeMismatch");
    return v.stringBytes(x);
}

const charLen = utf8.charLen;

// The Out sink for printing into a Buf. A print method can call format or
// join, so the Buf is the context of the Out and not a global.
fn bufSink(ctx: ?*anyopaque, bytes: []const u8) void {
    const b: *Buf = @ptrCast(@alignCast(ctx.?));
    b.append(bytes);
}

fn appendPrinted(b: *Buf, x: Value, readable: bool) void {
    var out: ops.Out = .{ .sink = bufSink, .ctx = b };
    ops.print(&out, x, readable);
    out.flush();
}

/// Append what `str` makes of the value.
fn appendStr(b: *Buf, x: Value) void {
    if (x == nil) return;
    if (v.isKind(x, v.Kind.string)) return b.append(v.stringBytes(x));
    appendPrinted(b, x, false);
}

/// The size of the joined text when all the items are strings (or nil), else null.
fn joinedSize(sep_len: usize, coll: Value) ?usize {
    var total: usize = 0;
    var items: usize = 0;
    var s = seq.seqOf(coll);
    while (s != nil) : (s = seq.next(s)) {
        const x = seq.first(s);
        if (x != nil) {
            if (!v.isKind(x, v.Kind.string)) return null;
            total += v.stringBytes(x).len;
        }
        items += 1;
    }
    if (items > 1) total += sep_len * (items - 1);
    return total;
}

pub fn join(sep: ?Value, coll: Value) Value {
    // When all are strings, the text is made once with its size, and a big one is not
    // copied again and again as a buffer grows.
    const sep_text: ?[]const u8 = if (sep) |x| (if (v.isKind(x, v.Kind.string)) v.stringBytes(x) else null) else "";
    if (sep_text) |st| {
        if (joinedSize(st.len, coll)) |total| {
            const obj = v.newObjectRaw(v.Kind.string, 1 + (total + 7) / 8);
            v.set(obj, 0, total);
            const dest: [*]u8 = memory.ptr(@as(usize, @intCast(obj)) + 16);
            var at: usize = 0;
            var first = true;
            var s = seq.seqOf(coll);
            while (s != nil) : (s = seq.next(s)) {
                if (!first and sep != null) {
                    @memcpy(dest[at..][0..st.len], st);
                    at += st.len;
                }
                first = false;
                const x = seq.first(s);
                if (x != nil) {
                    const bytes = v.stringBytes(x);
                    @memcpy(dest[at..][0..bytes.len], bytes);
                    at += bytes.len;
                }
            }
            return obj;
        }
    }
    var b = Buf.init(64);
    var s = seq.seqOf(coll);
    var first = true;
    while (s != nil) : (s = seq.next(s)) {
        if (!first and sep != null) appendStr(&b, sep.?);
        first = false;
        appendStr(&b, seq.first(s));
    }
    return b.finish();
}

pub fn splitOn(s: []const u8, sep: []const u8, limit: i64, whole: Value) Value {
    var parts = vec.Buf.init(64);
    var n: usize = 0;
    const max: usize = if (limit > 0) @intCast(limit) else std.math.maxInt(usize);
    var start: usize = 0;
    if (sep.len == 0) {
        while (start < s.len) {
            if (n + 1 == max) break;
            const len = charLen(s[start..]);
            parts.push(v.newString(s[start..][0..len]));
            n += 1;
            start += len;
        }
        if (start < s.len or n == 0) {
            parts.push(v.newString(s[start..]));
            n += 1;
        }
    } else {
        while (std.mem.indexOfPos(u8, s, start, sep)) |i| {
            if (n + 1 == max) break;
            parts.push(v.newString(s[start..i]));
            n += 1;
            start = i + sep.len;
        }
        parts.push(v.newString(s[start..]));
        n += 1;
    }
    if (n == 1) return vec.fromSlice(&.{whole});
    if (limit == 0) {
        while (n > 0 and v.stringBytes(parts.slice()[n - 1]).len == 0) n -= 1;
        return vec.fromSlice(parts.slice()[0..n]);
    }
    return parts.finish();
}

pub fn trim(s: []const u8, left: bool, right: bool) []const u8 {
    var r = s;
    if (left) r = std.mem.trimStart(u8, r, white_space);
    if (right) r = std.mem.trimEnd(u8, r, white_space);
    return r;
}

pub const Case = utf8.Case;

pub fn coerceString(x: Value) Value {
    if (v.isKind(x, v.Kind.string)) return x;
    if (x == nil) fatal("TypeMismatch");
    return ops.renderToString(&.{x}, false, "", true);
}

/// The string with the case of its letters changed. See utf8.zig for the letters.
pub fn mapCase(x: Value, how: Case) Value {
    const str = coerceString(x);
    const s = v.stringBytes(str);
    if (s.len == 0) return str;
    var b = Buf.init(s.len);
    utf8.mapCase(s, how, &b);
    return b.finish();
}

/// The string without the line ends at its end.
pub fn trimNewline(s: []const u8) []const u8 {
    return std.mem.trimEnd(u8, s, "\r\n");
}

/// The text with `\` and `$` quoted, for the replacement of a regular expression.
pub fn replace(x: Value, match: []const u8, with: []const u8, all: bool) Value {
    const str = coerceString(x);
    const s = v.stringBytes(str);
    if (match.len == 0) {
        if (with.len == 0) return str;
        if (!all) {
            var b = Buf.init(with.len + s.len);
            b.append(with);
            b.append(s);
            return b.finish();
        }
        var b = Buf.init(s.len + with.len * (s.len + 1));
        b.append(with);
        var i: usize = 0;
        while (i < s.len) {
            const n = charLen(s[i..]);
            b.append(s[i..][0..n]);
            b.append(with);
            i += n;
        }
        return b.finish();
    }
    var b = Buf.init(s.len + 16);
    var start: usize = 0;
    var found = false;
    while (std.mem.indexOfPos(u8, s, start, match)) |i| {
        found = true;
        b.append(s[start..i]);
        b.append(with);
        start = i + match.len;
        if (!all) break;
    }
    if (!found) return str;
    b.append(s[start..]);
    return b.finish();
}

pub fn reverse(x: Value) Value {
    const s = text(x);
    if (s.len == 0) return x;
    var b = Buf.init(s.len);
    var write: usize = s.len;
    var read: usize = 0;
    b.len = s.len;
    while (read < s.len) {
        const n = charLen(s[read..]);
        write -= n;
        @memcpy(b.ptr()[write..][0..n], s[read..][0..n]);
        read += n;
    }
    return b.finish();
}

pub fn format(args: []const Value) Value {
    if (args.len < 1) fatal("ArityMismatch");
    const f = text(args[0]);
    var out = Buf.init(f.len + 32);
    var next_arg: usize = 1;
    var i: usize = 0;
    while (i < f.len) {
        if (f[i] != '%') {
            out.append(f[i..][0..1]);
            i += 1;
            continue;
        }
        i += 1;
        var left = false;
        var zeros = false;
        while (i < f.len and (f[i] == '-' or f[i] == '0')) : (i += 1) {
            if (f[i] == '-') left = true else zeros = true;
        }
        var width: usize = 0;
        while (i < f.len and std.ascii.isDigit(f[i])) : (i += 1) width = appendDigit(width, f[i]);
        var precision: ?usize = null;
        if (i < f.len and f[i] == '.') {
            i += 1;
            var pr: usize = 0;
            while (i < f.len and std.ascii.isDigit(f[i])) : (i += 1) pr = appendDigit(pr, f[i]);
            precision = @min(pr, 20);
        }
        if (i >= f.len) fatal("TypeMismatch");
        const spec = f[i];
        i += 1;
        if (spec == '%') {
            out.append("%");
            continue;
        }
        if (next_arg >= args.len) fatal("ArityMismatch");
        const arg = args[next_arg];
        next_arg += 1;

        var piece = Buf.init(32);
        var numeric = false;
        switch (spec) {
            's', 'q' => appendPrinted(&piece, arg, spec == 'q'),
            'f' => {
                numeric = true;
                const x: f64 = if (v.isFloat(arg)) v.floatOf(arg) else if (v.isFixnum(arg)) @floatFromInt(v.unfix(arg)) else fatal("TypeMismatch");
                var tmp: [400]u8 = undefined;
                const t = std.fmt.float.render(&tmp, x, .{ .mode = .decimal, .precision = precision orelse 6 }) catch "?";
                piece.append(t);
            },
            'd', 'x', 'X' => {
                if (!v.isFixnum(arg)) fatal("TypeMismatch");
                numeric = true;
                const n = v.unfix(arg);
                const digits: u64 = @abs(n);
                if (n < 0) piece.append("-");
                var tmp: [32]u8 = undefined;
                const t = switch (spec) {
                    'd' => std.fmt.bufPrint(&tmp, "{d}", .{digits}),
                    'x' => std.fmt.bufPrint(&tmp, "{x}", .{digits}),
                    else => std.fmt.bufPrint(&tmp, "{X}", .{digits}),
                } catch "?";
                piece.append(t);
            },
            else => fatal("TypeMismatch"),
        }
        const pt = piece.ptr()[0..piece.len];
        const shown = utf8.count(pt);
        const pad = if (width > shown) width - shown else 0;
        if (left) {
            out.append(pt);
            out.appendN(' ', pad);
        } else if (zeros and numeric) {
            const sign: usize = if (pt.len > 0 and pt[0] == '-') 1 else 0;
            out.append(pt[0..sign]);
            out.appendN('0', pad);
            out.append(pt[sign..]);
        } else {
            out.appendN(' ', pad);
            out.append(pt);
        }
    }
    if (next_arg != args.len) fatal("ArityMismatch");
    return out.finish();
}

/// The number n with the digit c added at the end. A number that does not fit is an error.
fn appendDigit(n: usize, c: u8) usize {
    const shifted = std.math.mul(usize, n, 10) catch fatal("Overflow");
    return std.math.add(usize, shifted, c - '0') catch fatal("Overflow");
}

// Globs, as in Java.

pub fn globMatch(pattern: []const u8, subject: []const u8) bool {
    if (std.mem.indexOfScalar(u8, pattern, '{')) |open| {
        var depth: usize = 0;
        var i = open;
        var close: ?usize = null;
        while (i < pattern.len) : (i += 1) {
            if (pattern[i] == '\\') {
                i += 1;
            } else if (pattern[i] == '{') {
                depth += 1;
            } else if (pattern[i] == '}') {
                depth -= 1;
                if (depth == 0) {
                    close = i;
                    break;
                }
            }
        }
        if (close) |end| {
            var part_start = open + 1;
            var level: usize = 0;
            var j = open + 1;
            while (j <= end) : (j += 1) {
                const c = pattern[j];
                if (c == '\\') {
                    j += 1;
                } else if (c == '{') {
                    level += 1;
                } else if (c == '}' and level > 0) {
                    level -= 1;
                } else if ((c == ',' and level == 0) or j == end) {
                    var buf: [1024]u8 = undefined;
                    const total = open + (j - part_start) + (pattern.len - end - 1);
                    if (total > buf.len) fatal("TypeMismatch");
                    @memcpy(buf[0..open], pattern[0..open]);
                    @memcpy(buf[open..][0 .. j - part_start], pattern[part_start..j]);
                    @memcpy(buf[open + j - part_start ..][0 .. pattern.len - end - 1], pattern[end + 1 ..]);
                    if (globMatch(buf[0..total], subject)) return true;
                    part_start = j + 1;
                }
            }
            return false;
        }
    }
    return globHere(pattern, 0, subject, 0);
}

fn globHere(p: []const u8, p_start: usize, t: []const u8, t_start: usize) bool {
    var pi = p_start;
    var ti = t_start;
    while (pi < p.len) {
        switch (p[pi]) {
            '*' => {
                const deep = pi + 1 < p.len and p[pi + 1] == '*';
                const rest = pi + (if (deep) @as(usize, 2) else 1);
                var k = ti;
                while (true) {
                    if (globHere(p, rest, t, k)) return true;
                    if (k >= t.len or (!deep and t[k] == '/')) return false;
                    k += 1;
                }
            },
            '?' => {
                if (ti >= t.len or t[ti] == '/') return false;
                ti += charLen(t[ti..]);
                pi += 1;
            },
            '[' => {
                if (ti >= t.len or t[ti] == '/') return false;
                var j = pi + 1;
                const negate = j < p.len and (p[j] == '!' or p[j] == '^');
                if (negate) j += 1;
                var matched = false;
                var first = true;
                while (j < p.len and (p[j] != ']' or first)) : (first = false) {
                    var lo = p[j];
                    if (lo == '\\' and j + 1 < p.len) {
                        j += 1;
                        lo = p[j];
                    }
                    if (j + 2 < p.len and p[j + 1] == '-' and p[j + 2] != ']') {
                        const hi = p[j + 2];
                        if (t[ti] >= lo and t[ti] <= hi) matched = true;
                        j += 3;
                    } else {
                        if (t[ti] == lo) matched = true;
                        j += 1;
                    }
                }
                if (j >= p.len) return false;
                if (matched == negate) return false;
                ti += 1;
                pi = j + 1;
            },
            '\\' => {
                pi += 1;
                if (pi >= p.len or ti >= t.len or p[pi] != t[ti]) return false;
                pi += 1;
                ti += 1;
            },
            else => {
                if (ti >= t.len or p[pi] != t[ti]) return false;
                pi += 1;
                ti += 1;
            },
        }
    }
    return ti == t.len;
}

fn splitIdent(s: []const u8) struct { ns: ?[]const u8, name: []const u8 } {
    if (!std.mem.eql(u8, s, "/")) {
        if (std.mem.indexOfScalar(u8, s, '/')) |i| return .{ .ns = s[0..i], .name = s[i + 1 ..] };
    }
    return .{ .ns = null, .name = s };
}

fn compareIdent(a: []const u8, b: []const u8) std.math.Order {
    const pa = splitIdent(a);
    const pb = splitIdent(b);
    if (pa.ns == null and pb.ns != null) return .lt;
    if (pa.ns != null and pb.ns == null) return .gt;
    if (pa.ns != null) {
        const ns_ord = std.mem.order(u8, pa.ns.?, pb.ns.?);
        if (ns_ord != .eq) return ns_ord;
    }
    return std.mem.order(u8, pa.name, pb.name);
}

fn orderToInt(o: std.math.Order) i64 {
    return switch (o) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

/// Compares two instances for `compare` when the type of the first has the
/// protocol Comparable (ADR 0023). The VM sets it. The Zig code cannot call the
/// method of the type, so it asks the VM, which calls program code.
pub var compare_hook: ?*const fn (Value, Value) i64 = null;

/// -1, 0 or 1 for nil, booleans, numbers, strings, keywords, symbols or vectors,
/// and for an instance of a type with Comparable.
pub fn compare(a: Value, b: Value) i64 {
    if (a == nil) return if (b == nil) 0 else -1;
    if (b == nil) return 1;
    if ((a == v.false_ or a == v.true_) and (b == v.false_ or b == v.true_)) {
        return if (a == b) 0 else if (a == v.false_) -1 else 1;
    }
    if (v.isFixnum(a) and v.isFixnum(b)) return orderToInt(std.math.order(v.unfix(a), v.unfix(b)));
    if ((v.isFixnum(a) or v.isFloat(a)) and (v.isFixnum(b) or v.isFloat(b))) {
        const x = if (v.isFixnum(a)) @as(f64, @floatFromInt(v.unfix(a))) else v.floatOf(a);
        const y = if (v.isFixnum(b)) @as(f64, @floatFromInt(v.unfix(b))) else v.floatOf(b);
        return if (x < y) -1 else if (x > y) 1 else 0;
    }
    if (v.isObject(a) and v.kindOf(a) == v.Kind.instance and v.getNum(v.get(a, 0), 5) & L.Protocol.comparable != 0) {
        const f = compare_hook orelse fatal("Unsupported: a Comparable type is used while no program runs");
        return f(a, b);
    }
    if (!v.isObject(a) or !v.isObject(b)) fatal("TypeMismatch");
    const ka = v.kindOf(a);
    if (ka != v.kindOf(b)) fatal("TypeMismatch");
    if (ka == v.Kind.vector) {
        const na = vec.count(a);
        const nb = vec.count(b);
        if (na != nb) return orderToInt(std.math.order(na, nb));
        for (0..na) |i| {
            const c = compare(vec.nth(a, i).?, vec.nth(b, i).?);
            if (c != 0) return c;
        }
        return 0;
    }
    return orderToInt(switch (ka) {
        v.Kind.string => std.mem.order(u8, v.stringBytes(a), v.stringBytes(b)),
        v.Kind.keyword, v.Kind.symbol => compareIdent(v.keywordBytes(a), v.keywordBytes(b)),
        else => fatal("TypeMismatch"),
    });
}
