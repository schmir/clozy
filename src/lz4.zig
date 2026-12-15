//! LZ4 block format, without frames: the compression of a packed program
//! (payload.zig). Decoding is fast and needs little code in the stub
//! (ADR 0014).
//!
//! A block is a list of sequences. A sequence is a token (high 4 bits: the
//! number of literals, low 4 bits: the match length less 4), more length
//! bytes when a 4-bit field is 15, the literals, then the offset of the match
//! (u16, little-endian) and more match length bytes. The last sequence has
//! literals only.
const std = @import("std");
const Allocator = std.mem.Allocator;

const min_match = 4;
const window = 65535;
const hash_bits = 16;
/// How many earlier positions with the same hash compress looks at.
const max_chain = 256;

fn hash4(bytes: []const u8, i: usize) usize {
    const x = std.mem.readInt(u32, bytes[i..][0..4], .little);
    return (x *% 2654435761) >> (32 - hash_bits);
}

const Match = struct { len: usize = 0, off: usize = 0 };

const Finder = struct {
    src: []const u8,
    head: []u32,
    prev: []u32,
    /// Positions before this are in the chains.
    next: usize = 0,

    /// Add each position up to `to` (not included) to the chains.
    fn insertTo(f: *Finder, to: usize) void {
        while (f.next < to) : (f.next += 1) {
            if (f.next + min_match > f.src.len) continue;
            const h = hash4(f.src, f.next);
            f.prev[f.next & window] = f.head[h];
            f.head[h] = @intCast(f.next + 1);
        }
    }

    /// The longest earlier match at `i`. The last 5 bytes are always
    /// literals, as in other LZ4 encoders.
    fn longest(f: *Finder, i: usize) Match {
        f.insertTo(i);
        const limit = f.src.len -| 5;
        if (i + min_match > limit) return .{};
        var best: Match = .{};
        var cand = f.head[hash4(f.src, i)];
        var depth: usize = 0;
        while (cand != 0 and depth < max_chain) : (depth += 1) {
            const p: usize = cand - 1;
            if (i - p > window) break;
            if (f.src[p + best.len] == f.src[i + best.len]) {
                var n: usize = 0;
                while (i + n < limit and f.src[p + n] == f.src[i + n]) n += 1;
                if (n > best.len) {
                    best = .{ .len = n, .off = i - p };
                    if (i + n >= limit) break;
                }
            }
            const next = f.prev[p & window];
            // A chain entry of an older position that the slot now holds.
            if (next == 0 or next - 1 >= p) break;
            cand = next;
        }
        return if (best.len >= min_match) best else .{};
    }
};

fn putLength(out: *std.ArrayList(u8), gpa: Allocator, rest: usize) Allocator.Error!void {
    var n = rest;
    while (n >= 255) : (n -= 255) try out.append(gpa, 255);
    try out.append(gpa, @intCast(n));
}

fn putSequence(out: *std.ArrayList(u8), gpa: Allocator, literals: []const u8, m: ?Match) Allocator.Error!void {
    const ml: usize = if (m) |x| x.len - min_match else 0;
    const token: u8 = (@as(u8, @intCast(@min(literals.len, 15))) << 4) | @as(u8, @intCast(@min(ml, 15)));
    try out.append(gpa, token);
    if (literals.len >= 15) try putLength(out, gpa, literals.len - 15);
    try out.appendSlice(gpa, literals);
    if (m) |x| {
        try out.appendSlice(gpa, &.{ @truncate(x.off), @truncate(x.off >> 8) });
        if (ml >= 15) try putLength(out, gpa, ml - 15);
    }
}

/// The block of src. Caller owns the result.
pub fn compress(gpa: Allocator, src: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, src.len / 2 + 16);
    const head = try gpa.alloc(u32, 1 << hash_bits);
    defer gpa.free(head);
    @memset(head, 0);
    const prev = try gpa.alloc(u32, window + 1);
    defer gpa.free(prev);
    @memset(prev, 0);
    var f: Finder = .{ .src = src, .head = head, .prev = prev };
    var anchor: usize = 0;
    var i: usize = 0;
    while (i < src.len) {
        var m = f.longest(i);
        if (m.len == 0) {
            i += 1;
            continue;
        }
        // Lazy: a longer match at the next byte is better than this one.
        while (true) {
            const later = f.longest(i + 1);
            if (later.len <= m.len + 1) break;
            i += 1;
            m = later;
        }
        try putSequence(&out, gpa, src[anchor..i], m);
        i += m.len;
        anchor = i;
    }
    try putSequence(&out, gpa, src[anchor..], null);
    return out.toOwnedSlice(gpa);
}

/// Decode `block` into `out`, which must have the size of the original
/// exactly. Damaged data never reads or writes out of bounds.
pub fn decompress(block: []const u8, out: []u8) error{Damaged}!void {
    var i: usize = 0;
    var o: usize = 0;
    while (true) {
        if (i >= block.len) return error.Damaged;
        const token = block[i];
        i += 1;
        var lit: usize = token >> 4;
        if (lit == 15) lit += try getLength(block, &i);
        if (lit > block.len - i or lit > out.len - o) return error.Damaged;
        if (lit <= 16 and block.len - i >= 16 and out.len - o >= 16) {
            // Most runs of literals are short: one fixed copy, which may
            // write past them (the next steps write those bytes again).
            out[o..][0..16].* = block[i..][0..16].*;
        } else @memcpy(out[o..][0..lit], block[i..][0..lit]);
        i += lit;
        o += lit;
        if (i == block.len) break;
        if (block.len - i < 2) return error.Damaged;
        const off: usize = @as(usize, block[i]) | @as(usize, block[i + 1]) << 8;
        i += 2;
        if (off == 0 or off > o) return error.Damaged;
        var ml: usize = token & 15;
        if (ml == 15) ml += try getLength(block, &i);
        ml += min_match;
        if (ml > out.len - o) return error.Damaged;
        if (off >= 8 and out.len - o >= ml + 8) {
            // Copies of 8 bytes. Each reads bytes that are already written,
            // because the offset is at least 8. The last may write past the
            // match; the next steps write those bytes again.
            var k: usize = 0;
            while (k < ml) : (k += 8) out[o + k ..][0..8].* = out[o + k - off ..][0..8].*;
        } else if (off >= ml) {
            @memcpy(out[o..][0..ml], out[o - off ..][0..ml]);
        } else {
            // The match overlaps the bytes it writes: copy forward, one at a time.
            for (0..ml) |k| out[o + k] = out[o - off + k];
        }
        o += ml;
    }
    if (o != out.len) return error.Damaged;
}

fn getLength(block: []const u8, i: *usize) error{Damaged}!usize {
    var n: usize = 0;
    while (true) {
        if (i.* >= block.len) return error.Damaged;
        const b = block[i.*];
        i.* += 1;
        n += b;
        if (b != 255) return n;
        // No real length is this long: the data is damaged.
        if (n > 1 << 40) return error.Damaged;
    }
}

test "compress and decompress give the data back" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    const cases = [_]usize{ 0, 1, 4, 5, 12, 13, 100, 70_000, 300_000 };
    for (cases) |n| {
        const data = try gpa.alloc(u8, n);
        defer gpa.free(data);
        // Runs, repeats far and near, and noise.
        for (data, 0..) |*b, k| b.* = switch ((k / 1000) % 4) {
            0 => @truncate(k / 7),
            1 => 'a',
            2 => r.int(u8),
            else => if (k >= 1000) data[k - 997] else 0,
        };
        const block = try compress(gpa, data);
        defer gpa.free(block);
        const back = try gpa.alloc(u8, n);
        defer gpa.free(back);
        try decompress(block, back);
        try std.testing.expectEqualSlices(u8, data, back);
    }
}

test "damaged blocks do not crash" {
    const gpa = std.testing.allocator;
    var data: [20_000]u8 = undefined;
    for (&data, 0..) |*b, k| b.* = @truncate(k * 31 / 7);
    const block = try compress(gpa, &data);
    defer gpa.free(block);
    const bad = try gpa.dupe(u8, block);
    defer gpa.free(bad);
    var back: [20_000]u8 = undefined;
    for (0..bad.len) |k| {
        for ([_]u8{ 0x01, 0x5a, 0xff }) |x| {
            bad[k] ^= x;
            decompress(bad, &back) catch {};
            bad[k] ^= x;
        }
    }
    try std.testing.expectError(error.Damaged, decompress(block[0 .. block.len - 1], &back));
    try std.testing.expectError(error.Damaged, decompress(block, back[0 .. back.len - 1]));
}
