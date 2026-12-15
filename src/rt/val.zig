//! Values and the objects that are not collections. See layout.zig.
const std = @import("std");
const L = @import("layout.zig");
const heap = @import("heap.zig");
const memory = @import("memory.zig");

pub const Value = u64;
pub const nil: Value = L.nil;
pub const false_: Value = L.false_;
pub const true_: Value = L.true_;
pub const Kind = L.Kind;

pub inline fn word(addr: usize) *u64 {
    return @ptrCast(@alignCast(memory.ptr(addr)));
}

pub inline fn isFixnum(v: Value) bool {
    return v & 1 == 1;
}

pub inline fn isObject(v: Value) bool {
    return v & 7 == 0 and v != 0;
}

pub inline fn fix(n: i64) Value {
    return (@as(u64, @bitCast(n)) << 1) | 1;
}

pub inline fn unfix(v: Value) i64 {
    return @as(i64, @bitCast(v)) >> 1;
}

pub inline fn truthy(v: Value) bool {
    return v != nil and v != false_;
}

pub inline fn boolean(b: bool) Value {
    return if (b) true_ else false_;
}

pub inline fn kindOf(v: Value) u8 {
    return if (isObject(v)) @intCast(word(@intCast(v)).* & 0xff) else 0;
}

pub inline fn isKind(v: Value, kind: u8) bool {
    return isObject(v) and kindOf(v) == kind;
}

/// The number of words after the header.
pub inline fn wordsOf(v: Value) usize {
    return @intCast(word(@intCast(v)).* >> 32);
}

/// Word `i` after the header.
/// get under another name, for the Interner, whose own get hides it.
const field = get;

pub inline fn get(v: Value, i: usize) Value {
    return word(@as(usize, @intCast(v)) + 8 + 8 * i).*;
}

pub inline fn set(v: Value, i: usize, x: Value) void {
    word(@as(usize, @intCast(v)) + 8 + 8 * i).* = x;
}

/// A number in a word of an object. It is shifted, so the collector ignores it.
pub inline fn getNum(v: Value, i: usize) usize {
    return @intCast(unfix(get(v, i)));
}

pub inline fn setNum(v: Value, i: usize, n: usize) void {
    set(v, i, fix(@intCast(n)));
}

pub inline fn newObject(kind: u8, words: usize) Value {
    return heap.alloc(kind, words);
}

/// Like `newObject`, but the words are not set. The caller sets all of them.
pub inline fn newObjectRaw(kind: u8, words: usize) Value {
    return heap.allocZ(kind, words, false);
}

// Floats

pub fn newFloat(f: f64) Value {
    const o = newObjectRaw(Kind.float, 1);
    set(o, 0, @bitCast(f));
    return o;
}

pub inline fn isFloat(x: Value) bool {
    return isKind(x, Kind.float);
}

pub inline fn floatOf(x: Value) f64 {
    return @bitCast(get(x, 0));
}

// Strings

fn byteWords(len: usize) usize {
    return (len + 7) / 8;
}

pub fn newString(bytes: []const u8) Value {
    const bw = byteWords(bytes.len);
    const v = newObjectRaw(Kind.string, 1 + bw);
    set(v, 0, bytes.len);
    if (bw > 0) set(v, bw, 0);
    @memcpy(memory.ptr(@as(usize, @intCast(v)) + 16)[0..bytes.len], bytes);
    return v;
}

/// A string of `a` followed by `b`.
pub fn newString2(a: []const u8, b: []const u8) Value {
    const total = a.len + b.len;
    const bw = byteWords(total);
    const v = newObjectRaw(Kind.string, 1 + bw);
    set(v, 0, total);
    if (bw > 0) set(v, bw, 0);
    const dst = memory.ptr(@as(usize, @intCast(v)) + 16);
    @memcpy(dst[0..a.len], a);
    @memcpy(dst[a.len..total], b);
    return v;
}

pub fn stringBytes(v: Value) []const u8 {
    const addr: usize = @intCast(v);
    const len: usize = @intCast(word(addr + 8).*);
    return memory.constPtr(addr + 16)[0..len];
}

// Keywords are made once for each name, so two keywords are equal when their addresses are.

fn hashBytes(bytes: []const u8) u32 {
    const k: u64 = 0x517cc1b727220a95;
    var h: u64 = @as(u64, bytes.len) *% k;
    var p = bytes;
    while (p.len >= 8) {
        const w = std.mem.readInt(u64, p[0..8], .little);
        h = (std.math.rotl(u64, h, 5) ^ w) *% k;
        p = p[8..];
    }
    if (p.len >= 4) {
        const w = std.mem.readInt(u32, p[0..4], .little);
        h = (std.math.rotl(u64, h, 5) ^ w) *% k;
        p = p[4..];
    }
    if (p.len >= 2) {
        const w = std.mem.readInt(u16, p[0..2], .little);
        h = (std.math.rotl(u64, h, 5) ^ w) *% k;
        p = p[2..];
    }
    if (p.len >= 1) {
        h = (std.math.rotl(u64, h, 5) ^ p[0]) *% k;
    }
    h ^= h >> 33;
    h *%= 0xff51afd7ed558ccd;
    h ^= h >> 33;
    return @truncate(h);
}

pub fn keywordBytes(v: Value) []const u8 {
    const addr: usize = @intCast(v);
    const len: usize = @intCast(word(addr + 16).*);
    return memory.constPtr(addr + 24)[0..len];
}

/// The objects of a kind that are made once for each name.
const Interner = struct {
    kind: u8,
    table: [*]u64 = undefined,
    size: usize = 0,
    count: usize = 0,
    /// The index of the table in the roots of the heap.
    root: usize = 0,

    fn insert(t: [*]u64, size: usize, obj: Value) void {
        const mask = size - 1;
        var i: usize = @as(usize, hashKeyword(obj)) & mask;
        while (t[i] != 0) i = (i + 1) & mask;
        t[i] = obj;
    }

    fn get(self: *Interner, name: []const u8) Value {
        return self.getWithHash(name, hashBytes(name));
    }

    fn getWithHash(self: *Interner, name: []const u8, h: u32) Value {
        if (self.size == 0) {
            self.size = 256;
            const mem = heap.allocPermanent(self.size * 8);
            self.table = @ptrCast(@alignCast(memory.ptr(mem)));
            self.root = heap.rootCount();
            heap.addRoot(mem, self.size);
        }
        const mask = self.size - 1;
        var i: usize = h & mask;
        while (self.table[i] != 0) : (i = (i + 1) & mask) {
            const obj = self.table[i];
            // Word 0 is the hash: most other names stop there.
            if (field(obj, 0) == h and std.mem.eql(u8, keywordBytes(obj), name)) return obj;
        }
        const bw = byteWords(name.len);
        const obj = newObjectRaw(self.kind, 2 + bw);
        set(obj, 0, h);
        set(obj, 1, name.len);
        if (bw > 0) set(obj, 1 + bw, 0);
        @memcpy(memory.ptr(@as(usize, @intCast(obj)) + 24)[0..name.len], name);
        if ((self.count + 1) * 2 > self.size) {
            const new_size = self.size * 2;
            const mem = heap.allocPermanent(new_size * 8);
            const t: [*]u64 = @ptrCast(@alignCast(memory.ptr(mem)));
            for (self.table[0..self.size]) |old| if (old != 0) insert(t, new_size, old);
            self.table = t;
            self.size = new_size;
            heap.setRoot(self.root, mem, new_size);
            insert(self.table, self.size, obj);
        } else {
            self.table[i] = obj;
        }
        self.count += 1;
        return obj;
    }
};

var keywords: Interner = .{ .kind = Kind.keyword };
var symbols: Interner = .{ .kind = Kind.symbol };

/// The keyword that has this name (without the colon).
pub fn keyword(name: []const u8) Value {
    return keywords.get(name);
}

/// The keyword that has this name (without the colon). `h` must be
/// `hashBytesOf(name)`: the caller has it already, so it is not computed again.
pub fn keywordWithHash(name: []const u8, h: u32) Value {
    return keywords.getWithHash(name, h);
}

/// The symbol that has this name.
pub fn symbol(name: []const u8) Value {
    return symbols.get(name);
}

pub fn hashKeyword(v: Value) u32 {
    return @intCast(get(v, 0) & 0xffff_ffff);
}

pub fn hashString(v: Value) u32 {
    return hashBytes(stringBytes(v));
}

pub fn hashBytesOf(bytes: []const u8) u32 {
    return hashBytes(bytes);
}
