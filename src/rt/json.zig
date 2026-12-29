//! JSON text to values and back.
//!
//! An object is a map, an array is a vector. A number with a fraction or an
//! exponent is a float. An integer too large for a fixnum is an error. The writer gives a map as an object (a key is a string, a
//! keyword or a symbol), any sequence or set as an array, and a keyword or a
//! symbol as a string.
const std = @import("std");
const v = @import("val.zig");
const vec = @import("vec.zig");
const hamt = @import("hamt.zig");
const hset = @import("hset.zig");
const seq = @import("seq.zig");
const ops = @import("ops.zig");
const err = @import("err.zig");
const memory = @import("memory.zig");
const L = @import("layout.zig");
const Value = v.Value;

/// The runtime stack is small. Deeper text is an error.
const max_depth = 128;

// Reading

const Scratch = struct {
    entries: std.ArrayListUnmanaged(hamt.Entry) = .empty,
    vals: std.ArrayListUnmanaged(Value) = .empty,

    fn reset(s: *Scratch) void {
        s.entries.clearRetainingCapacity();
        s.vals.clearRetainingCapacity();
    }

    fn trim(s: *Scratch) void {
        if (s.entries.capacity > 4096) {
            s.entries.deinit(std.heap.c_allocator);
            s.entries = .empty;
        } else {
            s.entries.clearRetainingCapacity();
        }
        if (s.vals.capacity > 4096) {
            s.vals.deinit(std.heap.c_allocator);
            s.vals = .empty;
        } else {
            s.vals.clearRetainingCapacity();
        }
    }
};

var scratch: Scratch = .{};

const KeySlot = struct {
    hash: u32 = 0,
    val: Value = 0,
};

const Keyed = struct {
    key: Value,
    hash: u32,
};

const pow10 = [23]f64{
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,
    1e8,  1e9,  1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
    1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
};

const Parser = struct {
    text: []const u8,
    pos: usize = 0,
    keywords: bool,
    key_cache_init: bool = false,
    key_cache: [256]KeySlot = undefined,

    fn fail(p: *Parser, what: []const u8) noreturn {
        var buf: [96]u8 = undefined;
        err.fatal(std.fmt.bufPrint(&buf, "JsonSyntax: {s} at byte {d}", .{ what, p.pos }) catch "JsonSyntax");
    }

    inline fn skip(p: *Parser) void {
        const text = p.text;
        var i = p.pos;
        if (i < text.len) {
            const c = text[i];
            if (c > ' ') return;
            if (c == ' ') {
                i += 1;
                if (i < text.len and text[i] > ' ') {
                    p.pos = i;
                    return;
                }
            }
        }
        while (i < text.len) : (i += 1) {
            const c = text[i];
            if (c > ' ') break;
            if (c != ' ' and c != '\t' and c != '\r' and c != '\n') break;
        }
        p.pos = i;
    }

    inline fn peek(p: *Parser) u8 {
        return if (p.pos < p.text.len) p.text[p.pos] else 0;
    }

    fn value(p: *Parser, depth: usize) Value {
        if (depth > max_depth) p.fail("nesting is too deep");
        p.skip();
        if (p.pos >= p.text.len) p.fail("unexpected end of text");
        const c = p.text[p.pos];
        switch (c) {
            '{' => return p.object(depth),
            '[' => return p.array(depth),
            '"' => return p.string(),
            't' => {
                if (p.pos + 4 <= p.text.len and std.mem.readInt(u32, p.text[p.pos..][0..4], .little) == std.mem.readInt(u32, "true", .little)) {
                    p.pos += 4;
                    return v.true_;
                }
                p.fail("unexpected character");
            },
            'f' => {
                if (p.pos + 5 <= p.text.len and std.mem.readInt(u32, p.text[p.pos..][0..4], .little) == std.mem.readInt(u32, "fals", .little) and p.text[p.pos + 4] == 'e') {
                    p.pos += 5;
                    return v.false_;
                }
                p.fail("unexpected character");
            },
            'n' => {
                if (p.pos + 4 <= p.text.len and std.mem.readInt(u32, p.text[p.pos..][0..4], .little) == std.mem.readInt(u32, "null", .little)) {
                    p.pos += 4;
                    return v.nil;
                }
                p.fail("unexpected character");
            },
            '-', '0'...'9' => return p.number(),
            else => p.fail("unexpected character"),
        }
    }

    fn number(p: *Parser) Value {
        const text = p.text;
        const start = p.pos;
        var i = start;
        const neg = text[i] == '-';
        if (neg) i += 1;
        const digits = i;
        if (digits >= text.len) {
            p.pos = digits;
            p.fail("bad number");
        }
        const first = text[digits];
        if (first < '0' or first > '9') {
            p.pos = digits;
            p.fail("bad number");
        }
        var acc: u64 = first - '0';
        i = digits + 1;
        var overflow = false;
        if (first == '0') {
            if (i < text.len and (text[i] -% '0') <= 9) {
                p.pos = i;
                p.fail("bad number");
            }
        } else {
            const limit = @min(text.len, digits + 18);
            while (i < limit) {
                const d = text[i] -% '0';
                if (d > 9) break;
                acc = acc * 10 + d;
                i += 1;
            }
            if (i == limit) {
                while (i < text.len) {
                    const d = text[i] -% '0';
                    if (d > 9) break;
                    overflow = true;
                    i += 1;
                }
            }
        }
        const c = if (i < text.len) text[i] else 0;
        if (c != '.' and c != 'e' and c != 'E') {
            p.pos = i;
            if (!overflow) {
                const n: i64 = if (neg) -@as(i64, @intCast(acc)) else @as(i64, @intCast(acc));
                return v.fix(n);
            }
            const n = std.fmt.parseInt(i64, text[start..i], 10) catch err.fatal("JsonNumber: number is too large");
            if (n > L.fix_max or n < L.fix_min) err.fatal("JsonNumber: number is too large");
            return v.fix(n);
        }
        var exact = !overflow and acc <= 9_007_199_254_740_991;
        var exp10: i32 = 0;
        if (c == '.') {
            i += 1;
            const frac = i;
            while (i < text.len) {
                const d = text[i] -% '0';
                if (d > 9) break;
                if (exact) {
                    if (acc <= 900_719_925_474_099) {
                        acc = acc * 10 + d;
                        if (acc > 9_007_199_254_740_991) exact = false;
                    } else {
                        exact = false;
                    }
                }
                i += 1;
            }
            if (i == frac) {
                p.pos = i;
                p.fail("bad number");
            }
            if (i - frac > 22) {
                exact = false;
            } else {
                exp10 = -@as(i32, @intCast(i - frac));
            }
        }
        if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
            i += 1;
            var exp_neg = false;
            if (i < text.len and (text[i] == '+' or text[i] == '-')) {
                exp_neg = text[i] == '-';
                i += 1;
            }
            const exp_start = i;
            var exp_val: i32 = 0;
            while (i < text.len) {
                const d = text[i] -% '0';
                if (d > 9) break;
                if (exp_val < 1000) exp_val = exp_val * 10 + d;
                i += 1;
            }
            if (i == exp_start) {
                p.pos = i;
                p.fail("bad number");
            }
            if (exp_val > 22) {
                exact = false;
            } else {
                exp10 += if (exp_neg) -exp_val else exp_val;
            }
        }
        p.pos = i;
        if (exact and exp10 >= -22 and exp10 <= 22) {
            var f: f64 = @floatFromInt(acc);
            if (exp10 > 0) {
                f *= pow10[@intCast(exp10)];
            } else if (exp10 < 0) {
                f /= pow10[@intCast(-exp10)];
            }
            if (neg) f = -f;
            return v.newFloat(f);
        }
        const f = std.fmt.parseFloat(f64, text[start..i]) catch p.fail("bad number");
        return v.newFloat(f);
    }

    inline fn hexVal(c: u8) ?u16 {
        return switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => null,
        };
    }

    fn hex4(p: *Parser) u21 {
        if (p.pos + 4 > p.text.len) p.fail("bad escape");
        const s = p.text[p.pos..][0..4];
        const h0 = hexVal(s[0]) orelse p.fail("bad escape");
        const h1 = hexVal(s[1]) orelse p.fail("bad escape");
        const h2 = hexVal(s[2]) orelse p.fail("bad escape");
        const h3 = hexVal(s[3]) orelse p.fail("bad escape");
        p.pos += 4;
        return (@as(u21, h0) << 12) | (@as(u21, h1) << 8) | (@as(u21, h2) << 4) | h3;
    }

    const StringScan = union(enum) {
        plain: []const u8,
        escaped: struct { start: usize, end: usize },
    };

    /// Scan from an opening `"` to its closing `"` using 16-byte SIMD chunks.
    /// For plain strings (no escapes), advances `p.pos` past the closing `"`.
    fn scanString(p: *Parser) StringScan {
        p.pos += 1;
        const start = p.pos;
        const text = p.text;
        const len = text.len;
        var i = start;
        var plain = true;
        const Vec16 = @Vector(16, u8);
        const v_quote: Vec16 = @splat('"');
        const v_bs: Vec16 = @splat('\\');
        const v_ctrl: Vec16 = @splat(0x20);

        while (true) {
            while (i + 16 <= len) {
                const chunk: Vec16 = text[i..][0..16].*;
                const special = (chunk == v_quote) | (chunk == v_bs) | (chunk < v_ctrl);
                const mask: u16 = @bitCast(special);
                if (mask != 0) {
                    i += @ctz(mask);
                    break;
                }
                i += 16;
            }
            if (i >= len) p.fail("unterminated string");
            const c = text[i];
            if (c == '"') {
                if (plain) {
                    p.pos = i + 1;
                    return .{ .plain = text[start..i] };
                }
                return .{ .escaped = .{ .start = start, .end = i } };
            }
            if (c < 0x20) {
                p.pos = i;
                p.fail("control character in string");
            }
            if (c == '\\') {
                plain = false;
                i += 2;
                continue;
            }
            i += 1;
        }
    }

    /// Decode an escaped JSON string spanning `p.pos .. end` into `out` (at least `end - p.pos` bytes).
    fn decodeEscaped(p: *Parser, end: usize, out: [*]u8) usize {
        const text = p.text;
        var n: usize = 0;
        while (p.pos < end) {
            const run_start = p.pos;
            while (p.pos < end and text[p.pos] != '\\') p.pos += 1;
            const run_len = p.pos - run_start;
            if (run_len > 0) {
                @memcpy(out[n..][0..run_len], text[run_start..p.pos]);
                n += run_len;
            }
            if (p.pos >= end) break;
            p.pos += 1; // skip '\'
            const e = text[p.pos];
            p.pos += 1;
            switch (e) {
                '"', '\\', '/' => {
                    out[n] = e;
                    n += 1;
                },
                'b' => {
                    out[n] = 8;
                    n += 1;
                },
                'f' => {
                    out[n] = 12;
                    n += 1;
                },
                'n' => {
                    out[n] = '\n';
                    n += 1;
                },
                'r' => {
                    out[n] = '\r';
                    n += 1;
                },
                't' => {
                    out[n] = '\t';
                    n += 1;
                },
                'u' => {
                    var cp = p.hex4();
                    if (cp >= 0xD800 and cp < 0xDC00) {
                        if (p.pos + 6 > text.len or text[p.pos] != '\\' or text[p.pos + 1] != 'u') p.fail("bad surrogate");
                        p.pos += 2;
                        const low = p.hex4();
                        if (low < 0xDC00 or low > 0xDFFF) p.fail("bad surrogate");
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
                    } else if (cp >= 0xDC00 and cp < 0xE000) {
                        p.fail("bad surrogate");
                    }
                    n += std.unicode.utf8Encode(cp, out[n..][0..4]) catch p.fail("bad escape");
                },
                else => p.fail("bad escape"),
            }
        }
        p.pos = end + 1;
        return n;
    }

    /// The string at the opening quote. The result has the decoded bytes.
    fn string(p: *Parser) Value {
        switch (p.scanString()) {
            .plain => |s| return v.newString(s),
            .escaped => |span| {
                // A decoded string is not longer than the text of it.
                const raw_len = span.end - span.start;
                const bw = (raw_len + 7) / 8;
                const obj = v.newObjectRaw(v.Kind.string, 1 + bw);
                if (bw > 0) v.set(obj, bw, 0);
                const out: [*]u8 = memory.ptr(@as(usize, @intCast(obj)) + 16);
                const n = p.decodeEscaped(span.end, out);
                v.set(obj, 0, n);
                return obj;
            },
        }
    }

    inline fn lookupKey(p: *Parser, bytes: []const u8) Keyed {
        const h = v.hashBytesOf(bytes);
        const slot = &p.key_cache[h & 255];
        if (slot.val != 0 and slot.hash == h) {
            const cached = if (p.keywords) v.keywordBytes(slot.val) else v.stringBytes(slot.val);
            if (std.mem.eql(u8, cached, bytes)) return .{ .key = slot.val, .hash = h };
        }
        const k = if (p.keywords) v.keywordWithHash(bytes, h) else v.newString(bytes);
        slot.* = .{ .hash = h, .val = k };
        return .{ .key = k, .hash = h };
    }

    /// An object key at the opening quote: caches repeated keys (both keywords
    /// and immutable strings) across the parse and returns the precomputed hash.
    fn objectKey(p: *Parser) Keyed {
        switch (p.scanString()) {
            .plain => |s| return p.lookupKey(s),
            .escaped => |span| {
                const raw_len = span.end - span.start;
                if (raw_len <= 256) {
                    var buf: [256]u8 = undefined;
                    const n = p.decodeEscaped(span.end, &buf);
                    return p.lookupKey(buf[0..n]);
                }
                const bw = (raw_len + 7) / 8;
                const obj = v.newObjectRaw(v.Kind.string, 1 + bw);
                if (bw > 0) v.set(obj, bw, 0);
                const out: [*]u8 = memory.ptr(@as(usize, @intCast(obj)) + 16);
                const n = p.decodeEscaped(span.end, out);
                v.set(obj, 0, n);
                const bytes = v.stringBytes(obj);
                const h = v.hashBytesOf(bytes);
                if (p.keywords) return .{ .key = v.keywordWithHash(bytes, h), .hash = h };
                return .{ .key = obj, .hash = h };
            },
        }
    }

    fn array(p: *Parser, depth: usize) Value {
        p.pos += 1;
        p.skip();
        if (p.peek() == ']') {
            p.pos += 1;
            return vec.empty();
        }
        var small: [32]Value = undefined;
        var len: usize = 0;
        var base: usize = 0;
        var using_scratch = false;
        while (true) {
            const item = p.value(depth + 1);
            if (!using_scratch) {
                if (len < small.len) {
                    small[len] = item;
                    len += 1;
                } else {
                    base = scratch.vals.items.len;
                    scratch.vals.ensureUnusedCapacity(std.heap.c_allocator, 64) catch err.fatal("OutOfMemory");
                    scratch.vals.appendSliceAssumeCapacity(&small);
                    scratch.vals.appendAssumeCapacity(item);
                    using_scratch = true;
                }
            } else {
                scratch.vals.append(std.heap.c_allocator, item) catch err.fatal("OutOfMemory");
            }
            p.skip();
            switch (p.peek()) {
                ',' => p.pos += 1,
                ']' => {
                    p.pos += 1;
                    if (!using_scratch) return vec.fromSlice(small[0..len]);
                    const out = vec.fromSlice(scratch.vals.items[base..]);
                    scratch.vals.items.len = base;
                    return out;
                },
                else => p.fail("expected , or ]"),
            }
        }
    }

    fn object(p: *Parser, depth: usize) Value {
        p.pos += 1;
        p.skip();
        if (p.peek() == '}') {
            p.pos += 1;
            return hamt.empty();
        }
        if (!p.key_cache_init) {
            p.key_cache = std.mem.zeroes([256]KeySlot);
            p.key_cache_init = true;
        }
        var pairs: [hamt.max_small * 2]Value = undefined;
        var hashes: [hamt.max_small]u32 = undefined;
        var n: usize = 0;
        var base: usize = 0;
        var order: u32 = 0;
        var using_trie = false;
        while (true) {
            p.skip();
            if (p.peek() != '"') p.fail("expected a string key");
            const k = p.objectKey();
            p.skip();
            if (p.peek() != ':') p.fail("expected :");
            p.pos += 1;
            const val = p.value(depth + 1);
            if (!using_trie) {
                var found: ?usize = null;
                if (p.keywords) {
                    for (0..n) |j| if (pairs[2 * j] == k.key) {
                        found = j;
                        break;
                    };
                } else {
                    for (0..n) |j| {
                        if (pairs[2 * j] == k.key or (hashes[j] == k.hash and std.mem.eql(u8, v.stringBytes(pairs[2 * j]), v.stringBytes(k.key)))) {
                            found = j;
                            break;
                        }
                    }
                }
                if (found) |j| {
                    pairs[2 * j + 1] = val;
                } else if (n < hamt.max_small) {
                    pairs[2 * n] = k.key;
                    pairs[2 * n + 1] = val;
                    hashes[n] = k.hash;
                    n += 1;
                } else {
                    using_trie = true;
                    base = scratch.entries.items.len;
                    scratch.entries.ensureUnusedCapacity(std.heap.c_allocator, hamt.max_small + 8) catch err.fatal("OutOfMemory");
                    for (0..n) |j| {
                        scratch.entries.appendAssumeCapacity(.{
                            .key = pairs[2 * j],
                            .val = pairs[2 * j + 1],
                            .hash = hashes[j],
                            .order = @intCast(j),
                        });
                    }
                    order = @intCast(n);
                    scratch.entries.appendAssumeCapacity(.{
                        .key = k.key,
                        .val = val,
                        .hash = k.hash,
                        .order = order,
                    });
                    order += 1;
                }
            } else {
                scratch.entries.append(std.heap.c_allocator, .{
                    .key = k.key,
                    .val = val,
                    .hash = k.hash,
                    .order = order,
                }) catch err.fatal("OutOfMemory");
                order += 1;
            }
            p.skip();
            switch (p.peek()) {
                ',' => p.pos += 1,
                '}' => {
                    p.pos += 1;
                    if (!using_trie) return hamt.makeSmallUnchecked(pairs[0 .. 2 * n]);
                    const out = hamt.fromEntries(scratch.entries.items[base..], p.keywords);
                    scratch.entries.items.len = base;
                    return out;
                },
                else => p.fail("expected , or }"),
            }
        }
    }
};

/// The value of the JSON text. With `keywords`, the keys are keywords.
pub fn read(text: []const u8, keywords: bool) Value {
    scratch.reset();
    var p: Parser = .{ .text = text, .keywords = keywords };
    const result = p.value(0);
    p.skip();
    if (p.pos != text.len) p.fail("extra text after the value");
    scratch.trim();
    return result;
}

// Writing

const Writer = struct {
    out: *ops.Out,
    indent: bool,

    fn newline(w: *Writer, depth: usize) void {
        if (!w.indent) return;
        w.out.put("\n");
        for (0..depth) |_| w.out.put("  ");
    }

    fn string(w: *Writer, bytes: []const u8) void {
        w.out.put("\"");
        var from: usize = 0;
        for (bytes, 0..) |c, i| {
            const esc: []const u8 = switch (c) {
                '"' => "\\\"",
                '\\' => "\\\\",
                '\n' => "\\n",
                '\r' => "\\r",
                '\t' => "\\t",
                8 => "\\b",
                12 => "\\f",
                0...7, 11, 14...31 => "",
                else => continue,
            };
            w.out.put(bytes[from..i]);
            from = i + 1;
            if (esc.len > 0) {
                w.out.put(esc);
            } else {
                var buf: [6]u8 = undefined;
                w.out.put(std.fmt.bufPrint(&buf, "\\u{x:0>4}", .{c}) catch "?");
            }
        }
        w.out.put(bytes[from..]);
        w.out.put("\"");
    }

    fn key(w: *Writer, k: Value) void {
        if (v.isKind(k, v.Kind.string)) return w.string(v.stringBytes(k));
        if (v.isKind(k, v.Kind.keyword) or v.isKind(k, v.Kind.symbol)) return w.string(v.keywordBytes(k));
        err.fatal("TypeMismatch");
    }

    fn items(w: *Writer, x: Value, depth: usize) void {
        var s = seq.seqOf(x);
        if (s == v.nil) return w.out.put("[]");
        w.out.put("[");
        var first = true;
        while (s != v.nil) : (s = seq.next(s)) {
            if (!first) w.out.put(",");
            first = false;
            w.newline(depth + 1);
            w.value(seq.first(s), depth + 1);
        }
        w.newline(depth);
        w.out.put("]");
    }

    fn newline_(w: *Writer, depth: usize) void {
        w.newline(depth);
    }

    fn object(w: *Writer, x: Value, depth: usize) void {
        if (hamt.count(x) == 0) return w.out.put("{}");
        w.out.put("{");
        var ctx: Entries = .{ .w = w, .depth = depth + 1 };
        hamt.forEach(x, &ctx, Entries.each);
        w.newline(depth);
        w.out.put("}");
    }

    fn value(w: *Writer, x: Value, depth: usize) void {
        if (depth > max_depth) err.fatal("JsonSyntax: nesting is too deep");
        if (x == v.nil) return w.out.put("null");
        if (x == v.true_) return w.out.put("true");
        if (x == v.false_) return w.out.put("false");
        if (v.isFixnum(x)) {
            var buf: [24]u8 = undefined;
            return w.out.put(std.fmt.bufPrint(&buf, "{d}", .{v.unfix(x)}) catch "0");
        }
        switch (v.kindOf(x)) {
            v.Kind.float => {
                const f = v.floatOf(x);
                if (std.math.isNan(f) or std.math.isInf(f)) err.fatal("TypeMismatch");
                ops.printFloatTo(w.out, f);
            },
            v.Kind.string => w.string(v.stringBytes(x)),
            v.Kind.keyword, v.Kind.symbol => w.string(v.keywordBytes(x)),
            v.Kind.map => w.object(x, depth),
            v.Kind.vector, v.Kind.cons, v.Kind.vseq, v.Kind.empty_list, v.Kind.set => w.items(x, depth),
            else => err.fatal("TypeMismatch"),
        }
    }
};

const Entries = struct {
    w: *Writer,
    depth: usize,
    first: bool = true,

    fn each(c: *Entries, k: Value, val: Value) void {
        if (!c.first) c.w.out.put(",");
        c.first = false;
        c.w.newline(c.depth);
        c.w.key(k);
        c.w.out.put(if (c.w.indent) ": " else ":");
        c.w.value(val, c.depth);
    }
};

var sink_dest: ?[*]u8 = null;
var sink_len: usize = 0;

fn countSink(_: ?*anyopaque, bytes: []const u8) void {
    sink_len += bytes.len;
}

fn copySink(_: ?*anyopaque, bytes: []const u8) void {
    @memcpy(sink_dest.?[sink_len..][0..bytes.len], bytes);
    sink_len += bytes.len;
}

/// The JSON text of a value, as a new string. With `indent`, it has lines and
/// two spaces for each level. The text is made twice: the first time only to
/// know its length.
pub fn write(x: Value, indent: bool) Value {
    sink_len = 0;
    var counter: ops.Out = .{ .sink = countSink };
    var w: Writer = .{ .out = &counter, .indent = indent };
    w.value(x, 0);
    counter.flush();
    const total = sink_len;
    const str = v.newObject(v.Kind.string, 1 + (total + 7) / 8);
    v.set(str, 0, total);
    sink_dest = memory.ptr(@as(usize, @intCast(str)) + 16);
    sink_len = 0;
    var writer: ops.Out = .{ .sink = copySink };
    var w2: Writer = .{ .out = &writer, .indent = indent };
    w2.value(x, 0);
    writer.flush();
    return str;
}
