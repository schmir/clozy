//! Calls of the host with values: the arguments are written as bytes, the host
//! does the work, and the reply is read back. See hostops.zig.
const std = @import("std");
const L = @import("layout.zig");
const v = @import("val.zig");
const vec = @import("vec.zig");
const hamt = @import("hamt.zig");
const hset = @import("hset.zig");
const seq = @import("seq.zig");
const err = @import("err.zig");
const ops = @import("hostops.zig");
const memory = @import("memory.zig");
const Value = v.Value;
const Tag = ops.Tag;

extern fn host_call(op: u32, ptr: u32, len: u32) i32;
extern fn host_reply(ptr: u32) void;
/// The length of the reply when it is one string, else -1. See `call`.
extern fn host_reply_string_len() i32;
extern fn host_reply_string(ptr: u32) void;

/// A string with at least this many bytes goes to the host as a reference.
const ref_min = 4096;

/// The host reads the arguments of `%load-module` as code (formcodec), which has
/// no references. So they always carry their strings.
const load_module_op = for (ops.list, 0..) |o, i| {
    if (std.mem.eql(u8, o.builtin, "load_module")) break i;
} else @compileError("hostops.zig has no load_module");

/// Writes bytes, or only counts them when `dest` is null.
const Writer = struct {
    dest: ?[*]u8 = null,
    len: usize = 0,
    /// Write a big string as a reference (see Tag.string_ref). Only for a call of the host
    /// that is answered before the next allocation.
    refs: bool = false,

    fn bytes(w: *Writer, b: []const u8) void {
        if (w.dest) |d| @memcpy(d[w.len..][0..b.len], b);
        w.len += b.len;
    }

    fn byte(w: *Writer, b: u8) void {
        w.bytes(&.{b});
    }

    fn u32_(w: *Writer, n: usize) void {
        w.bytes(&std.mem.toBytes(@as(u32, @intCast(n))));
    }
};

fn encode(w: *Writer, x: Value) void {
    if (x == v.nil) return w.byte(Tag.nil);
    if (x == v.false_) return w.byte(Tag.false_);
    if (x == v.true_) return w.byte(Tag.true_);
    if (v.isFixnum(x)) {
        w.byte(Tag.int);
        return w.bytes(&std.mem.toBytes(v.unfix(x)));
    }
    switch (v.kindOf(x)) {
        v.Kind.float => {
            w.byte(Tag.float);
            w.bytes(&std.mem.toBytes(v.floatOf(x)));
        },
        v.Kind.string => {
            const bytes = v.stringBytes(x);
            if (w.refs and bytes.len >= ref_min) {
                w.byte(Tag.string_ref);
                w.u32_(memory.offset(@intFromPtr(bytes.ptr)));
                w.u32_(bytes.len);
            } else {
                w.byte(Tag.string);
                w.u32_(bytes.len);
                w.bytes(bytes);
            }
        },
        v.Kind.keyword => {
            w.byte(Tag.keyword);
            w.u32_(v.keywordBytes(x).len);
            w.bytes(v.keywordBytes(x));
        },
        v.Kind.symbol => {
            w.byte(Tag.symbol);
            w.u32_(v.keywordBytes(x).len);
            w.bytes(v.keywordBytes(x));
        },
        v.Kind.cons, v.Kind.vseq, v.Kind.empty_list => {
            w.byte(Tag.list);
            w.u32_(seq.count(x));
            var s = seq.seqOf(x);
            while (s != v.nil) : (s = seq.next(s)) encode(w, seq.first(s));
        },
        v.Kind.set => {
            w.byte(Tag.set);
            w.u32_(hset.count(x));
            hset.forEach(x, w, encodeMember);
        },
        v.Kind.vector => {
            w.byte(Tag.vector);
            w.u32_(seq.count(x));
            var s = seq.seqOf(x);
            while (s != v.nil) : (s = seq.next(s)) encode(w, seq.first(s));
        },
        v.Kind.map => {
            w.byte(Tag.map);
            w.u32_(hamt.count(x));
            var ctx: *Writer = w;
            hamt.forEach(x, &ctx, encodeEntry);
        },
        else => err.fatal("TypeMismatch"),
    }
}

fn encodeMember(w: *Writer, x: Value) void {
    encode(w, x);
}

fn encodeEntry(w: **Writer, key: Value, val: Value) void {
    encode(w.*, key);
    encode(w.*, val);
}

const Reader = struct {
    p: [*]const u8,
    at: usize = 0,

    fn byte(r: *Reader) u8 {
        defer r.at += 1;
        return r.p[r.at];
    }

    fn u32_(r: *Reader) usize {
        var n: u32 = 0;
        @memcpy(std.mem.asBytes(&n), r.p[r.at..][0..4]);
        r.at += 4;
        return n;
    }

    fn slice(r: *Reader, n: usize) []const u8 {
        defer r.at += n;
        return r.p[r.at..][0..n];
    }
};

fn decode(r: *Reader) Value {
    switch (r.byte()) {
        Tag.nil => return v.nil,
        Tag.false_ => return v.false_,
        Tag.true_ => return v.true_,
        Tag.int => {
            var n: i64 = 0;
            @memcpy(std.mem.asBytes(&n), r.slice(8));
            if (n > L.fix_max or n < L.fix_min) err.fatal("IntegerTooBig");
            return v.fix(n);
        },
        Tag.float => {
            var f: f64 = 0;
            @memcpy(std.mem.asBytes(&f), r.slice(8));
            return v.newFloat(f);
        },
        Tag.string => {
            const n = r.u32_();
            return v.newString(r.slice(n));
        },
        Tag.keyword => {
            const n = r.u32_();
            return v.keyword(r.slice(n));
        },
        Tag.symbol => {
            const n = r.u32_();
            return v.symbol(r.slice(n));
        },
        Tag.list => {
            const n = r.u32_();
            if (n == 0) return seq.emptyList();
            var items: [256]Value = undefined;
            if (n > items.len) return decodeLongList(r, n);
            for (0..n) |i| items[i] = decode(r);
            var out = v.nil;
            var i = n;
            while (i > 0) {
                i -= 1;
                out = seq.cons(items[i], out);
            }
            return out;
        },
        Tag.vector => {
            var n = r.u32_();
            var out = vec.Buf.init(n);
            while (n > 0) : (n -= 1) out.push(decode(r));
            return out.finish();
        },
        Tag.set => {
            var out = hset.empty();
            var n = r.u32_();
            while (n > 0) : (n -= 1) out = hset.add(out, decode(r));
            return out;
        },
        Tag.map => {
            var out = hamt.empty();
            var n = r.u32_();
            while (n > 0) : (n -= 1) {
                const key = decode(r);
                out = hamt.assoc(out, key, decode(r));
            }
            return out;
        },
        Tag.failure => {
            const name_len = blk: {
                _ = r.byte(); // the tag of the name, a string
                break :blk r.u32_();
            };
            const name = r.slice(name_len);
            const detail = decode(r);
            err.failure(name, detail);
        },
        else => err.fatal("IoFailed"),
    }
}

fn decodeLongList(r: *Reader, n: usize) Value {
    var buf = vec.Buf.init(n);
    for (0..n) |_| buf.push(decode(r));
    return seq.listOfSlice(buf.slice());
}

// Code as data, for macros: the bytes that the host writes and reads.

/// The value that the bytes at `ptr` stand for.
pub fn decodeBytes(ptr: usize) Value {
    var r: Reader = .{ .p = memory.constPtr(ptr) };
    return decode(&r);
}

/// The bytes of a value, in a new string object. Gives the object.
pub fn encodeToObject(x: Value) Value {
    var w: Writer = .{};
    encode(&w, x);
    const obj = v.newObject(v.Kind.string, 1 + (w.len + 7) / 8);
    w.dest = memory.ptr(@as(usize, @intCast(obj)) + 16);
    w.len = 0;
    encode(&w, x);
    v.set(obj, 0, w.len);
    return obj;
}

/// Call the host function `op` with `args`, and give its result. An error of
/// the host becomes an exception of the program.
pub fn call(op: u32, args: []const Value) Value {
    var w: Writer = .{ .refs = op != load_module_op };
    w.byte(Tag.vector);
    w.u32_(args.len);
    for (args) |a| encode(&w, a);
    const request = v.newObject(v.Kind.string, 1 + (w.len + 7) / 8);
    const req_ptr = @as(usize, @intCast(request)) + 8;
    w.dest = memory.ptr(req_ptr);
    w.len = 0;
    w.byte(Tag.vector);
    w.u32_(args.len);
    for (args) |a| encode(&w, a);
    const n: usize = @intCast(host_call(op, @intCast(req_ptr), @intCast(w.len)));
    // A reply that is one string, a file for example, is written to the string that the program
    // gets, and not to a buffer first.
    const string_len = host_reply_string_len();
    if (string_len >= 0) {
        const len: usize = @intCast(string_len);
        const obj = v.newObjectRaw(v.Kind.string, 1 + (len + 7) / 8);
        v.set(obj, 0, len);
        if (len > 0) host_reply_string(@intCast(@as(usize, @intCast(obj)) + 16));
        return obj;
    }
    const reply = v.newObject(v.Kind.string, 1 + (n + 7) / 8);
    const reply_ptr = @as(usize, @intCast(reply)) + 8;
    host_reply(@intCast(reply_ptr));
    var r: Reader = .{ .p = memory.constPtr(reply_ptr) };
    return decode(&r);
}
