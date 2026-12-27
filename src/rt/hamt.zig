//! Persistent hash map: a hash array mapped trie.
//!
//! A map object has the words: count, root. The root is nil when the map is
//! empty. Each level of the trie uses 5 bits of the 32-bit hash of a key.
//!
//! An mnode has the bitmap in word 0. Then each bit that is set has two words:
//! a key and a value, or 0 and a child node. A cnode has keys and values one
//! after the other. All its keys have the same hash. It is at the bottom of
//! the trie, where there are no more bits of the hash.
//!
//! A small map (up to `max_small` entries) is not a trie. It has the count and
//! then the keys and values one after the other, in one object. An object with
//! an odd number of words is such a map, and one with two words is a trie. A
//! small map needs no hash.
//!
//! `dissoc` does not join a child that has only one entry to its parent. The
//! map stays correct, but it is less compact.
const std = @import("std");
const v = @import("val.zig");
const ops = @import("ops.zig");
const memory = @import("memory.zig");
const Value = v.Value;

pub const max_small = 8;

pub inline fn count(m: Value) usize {
    return v.getNum(m, 0);
}

inline fn isSmall(m: Value) bool {
    return v.wordsOf(m) & 1 == 1;
}

fn smallMake(n: usize) Value {
    const m = v.newObjectRaw(v.Kind.map, 1 + 2 * n);
    v.setNum(m, 0, n);
    return m;
}

/// The index of the key in a small map, or null.
fn smallFind(m: Value, key: Value) ?usize {
    ops.requireHashable(key);
    const n = count(m);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const k = v.get(m, 1 + 2 * i);
        if (ops.equal(k, key)) return i;
    }
    return null;
}

/// A map from keys and values that are one after the other. Gives null when a
/// key is there twice, or when there are too many for a small map.
pub fn fromPairs(items: []const Value) ?Value {
    const n = items.len / 2;
    if (n > max_small) return null;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        ops.requireHashable(items[2 * i]);
        var j: usize = 0;
        while (j < i) : (j += 1) if (ops.equal(items[2 * j], items[2 * i])) return null;
    }
    const m = smallMake(n);
    for (items, 0..) |x, k| v.set(m, 1 + k, x);
    return m;
}

/// Build a small map from already-deduplicated key/value pairs (`pairs.len <= 2 * max_small`).
pub fn makeSmallUnchecked(pairs: []const Value) Value {
    const n = pairs.len / 2;
    const m = smallMake(n);
    if (pairs.len > 0) {
        const d: [*]Value = @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(m)) + 16)));
        @memcpy(d[0..pairs.len], pairs);
    }
    return m;
}

fn toTrie(m: Value) Value {
    var out = make(0, v.nil);
    var i: usize = 0;
    while (i < count(m)) : (i += 1) out = assocHashed(out, v.get(m, 1 + 2 * i), v.get(m, 2 + 2 * i), ops.hash(v.get(m, 1 + 2 * i)));
    return out;
}

inline fn rootOf(m: Value) Value {
    return v.get(m, 1);
}

fn make(n: usize, root: Value) Value {
    const m = v.newObjectRaw(v.Kind.map, 2);
    v.setNum(m, 0, n);
    v.set(m, 1, root);
    return m;
}

pub fn empty() Value {
    return smallMake(0);
}

fn popcount(x: usize) usize {
    return @popCount(@as(u32, @intCast(x)));
}

inline fn bitmapOf(node: Value) usize {
    return v.getNum(node, 0);
}

fn slotOf(bitmap: usize, bit: u5) usize {
    return popcount(bitmap & ((@as(usize, 1) << bit) - 1));
}

fn bitAt(h: u32, shift: usize) u5 {
    return @intCast((h >> @intCast(shift)) & 31);
}

pub fn get(m: Value, key: Value) ?Value {
    if (isSmall(m)) {
        const i = smallFind(m, key) orelse return null;
        return v.get(m, 2 + 2 * i);
    }
    return getHashed(m, key, ops.hash(key));
}

pub fn getHashed(m: Value, key: Value, h: u32) ?Value {
    if (isSmall(m)) {
        const i = smallFind(m, key) orelse return null;
        return v.get(m, 2 + 2 * i);
    }
    var node = rootOf(m);
    var shift: usize = 0;
    while (v.isObject(node)) {
        if (v.kindOf(node) == v.Kind.cnode) {
            const n = v.wordsOf(node) / 2;
            var i: usize = 0;
            while (i < n) : (i += 1) {
                if (ops.equal(v.get(node, 2 * i), key)) return v.get(node, 2 * i + 1);
            }
            return null;
        }
        const bm = bitmapOf(node);
        const bit = bitAt(h, shift);
        if (bm & (@as(usize, 1) << bit) == 0) return null;
        const at = 1 + 2 * slotOf(bm, bit);
        const k = v.get(node, at);
        if (k == 0) {
            node = v.get(node, at + 1);
            shift += 5;
            continue;
        }
        return if (ops.equal(k, key)) v.get(node, at + 1) else null;
    }
    return null;
}

pub fn assoc(m: Value, key: Value, val: Value) Value {
    if (isSmall(m)) {
        const n = count(m);
        if (smallFind(m, key)) |i| {
            if (v.get(m, 2 + 2 * i) == val) return m;
            const out = smallMake(n);
            for (0..1 + 2 * n) |k| v.set(out, k, v.get(m, k));
            v.set(out, 2 + 2 * i, val);
            return out;
        }
        if (n < max_small) {
            const out = smallMake(n + 1);
            for (1..1 + 2 * n) |k| v.set(out, k, v.get(m, k));
            v.set(out, 1 + 2 * n, key);
            v.set(out, 2 + 2 * n, val);
            return out;
        }
        return assocHashed(toTrie(m), key, val, ops.hash(key));
    }
    return assocHashed(m, key, val, ops.hash(key));
}

pub fn assocHashed(m: Value, key: Value, val: Value, h: u32) Value {
    var added = false;
    const root = insert(rootOf(m), 0, h, key, val, &added);
    return make(count(m) + @intFromBool(added), root);
}

fn insert(node: Value, shift: usize, h: u32, key: Value, val: Value, added: *bool) Value {
    if (shift >= 32) return insertCollision(node, key, val, added);
    if (!v.isObject(node)) {
        const out = v.newObject(v.Kind.mnode, 3);
        v.setNum(out, 0, @as(usize, 1) << bitAt(h, shift));
        v.set(out, 1, key);
        v.set(out, 2, val);
        added.* = true;
        return out;
    }
    const bm = bitmapOf(node);
    const bit = bitAt(h, shift);
    const slot = slotOf(bm, bit);
    const at = 1 + 2 * slot;
    const n = v.wordsOf(node);
    if (bm & (@as(usize, 1) << bit) == 0) {
        const out = v.newObject(v.Kind.mnode, n + 2);
        v.setNum(out, 0, bm | (@as(usize, 1) << bit));
        copyWords(out, 1, node, 1, at - 1);
        v.set(out, at, key);
        v.set(out, at + 1, val);
        copyWords(out, at + 2, node, at, n - at);
        added.* = true;
        return out;
    }
    const k = v.get(node, at);
    const out = v.newObject(v.Kind.mnode, n);
    copyWords(out, 0, node, 0, n);
    if (k == 0) {
        v.set(out, at + 1, insert(v.get(node, at + 1), shift + 5, h, key, val, added));
    } else if (ops.equal(k, key)) {
        v.set(out, at + 1, val);
    } else {
        // Two keys in one place: they go into a node one level down.
        var ignored = false;
        const old_h = ops.hash(k);
        const sub = insert(v.nil, shift + 5, old_h, k, v.get(node, at + 1), &ignored);
        v.set(out, at, 0);
        v.set(out, at + 1, insert(sub, shift + 5, h, key, val, added));
    }
    return out;
}

fn insertCollision(node: Value, key: Value, val: Value, added: *bool) Value {
    const n = if (v.isObject(node)) v.wordsOf(node) else 0;
    var i: usize = 0;
    while (i < n) : (i += 2) {
        if (ops.equal(v.get(node, i), key)) {
            const out = v.newObject(v.Kind.cnode, n);
            copyWords(out, 0, node, 0, n);
            v.set(out, i + 1, val);
            return out;
        }
    }
    const out = v.newObject(v.Kind.cnode, n + 2);
    copyWords(out, 0, node, 0, n);
    v.set(out, n, key);
    v.set(out, n + 1, val);
    added.* = true;
    return out;
}

fn copyWords(dst: Value, dst_at: usize, src: Value, src_at: usize, len: usize) void {
    if (len == 0) return;
    const d: [*]u64 = @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(dst)) + 8 + 8 * dst_at)));
    const s: [*]const u64 = @ptrCast(@alignCast(memory.constPtr(@as(usize, @intCast(src)) + 8 + 8 * src_at)));
    @memcpy(d[0..len], s[0..len]);
}

/// An entry for bulk HAMT construction via `fromEntries`.
pub const Entry = struct {
    key: Value,
    val: Value,
    hash: u32,
    order: u32,
};

inline fn keyEqual(a: Value, b: Value, comptime is_kw: bool) bool {
    if (is_kw) return a == b;
    return a == b or std.mem.eql(u8, v.stringBytes(a), v.stringBytes(b));
}

/// Build a fresh HAMT from `entries` in one pass per level (32-way radix
/// partition). Each `mnode` is allocated once at its exact final size with
/// zero intermediate garbage nodes. Duplicate keys keep the entry with the
/// largest `order`. Modifies `entries` in place.
pub fn fromEntries(entries: []Entry, is_kw: bool) Value {
    if (entries.len == 0) return empty();
    var total_count: usize = 0;
    const root = if (is_kw)
        buildNode(entries, 0, &total_count, true)
    else
        buildNode(entries, 0, &total_count, false);
    return make(total_count, root);
}

fn buildNode(entries: []Entry, shift: usize, total_count: *usize, comptime is_kw: bool) Value {
    if (shift >= 32) {
        var uniq: usize = 0;
        for (entries) |e| {
            var found: ?usize = null;
            for (0..uniq) |j| {
                if (keyEqual(entries[j].key, e.key, is_kw)) {
                    found = j;
                    break;
                }
            }
            if (found) |j| {
                if (e.order > entries[j].order) entries[j] = e;
            } else {
                entries[uniq] = e;
                uniq += 1;
            }
        }
        const out = v.newObjectRaw(v.Kind.cnode, 2 * uniq);
        const words: [*]Value = @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(out)) + 8)));
        for (0..uniq) |j| {
            words[2 * j] = entries[j].key;
            words[2 * j + 1] = entries[j].val;
        }
        total_count.* += uniq;
        return out;
    }

    var counts: [32]u32 = @splat(0);
    var bm: u32 = 0;
    var has_multi = false;
    const s: u5 = @intCast(shift);
    for (entries) |e| {
        const bit: u5 = @intCast((e.hash >> s) & 31);
        const mask = @as(u32, 1) << bit;
        if (bm & mask != 0) has_multi = true;
        bm |= mask;
        counts[bit] += 1;
    }

    const n_slots: usize = @popCount(bm);
    const node = v.newObjectRaw(v.Kind.mnode, 1 + 2 * n_slots);
    const words: [*]Value = @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(node)) + 8)));
    words[0] = v.fix(@intCast(bm));

    if (!has_multi) {
        for (entries) |e| {
            const bit: u5 = @intCast((e.hash >> s) & 31);
            const slot: usize = @popCount(bm & ((@as(u32, 1) << bit) - 1));
            words[1 + 2 * slot] = e.key;
            words[2 + 2 * slot] = e.val;
        }
        total_count.* += entries.len;
        return node;
    }

    var starts: [32]u32 = undefined;
    var ends: [32]u32 = undefined;
    var pos: u32 = 0;
    {
        var rem = bm;
        while (rem != 0) {
            const b: u5 = @intCast(@ctz(rem));
            rem &= rem - 1;
            starts[b] = pos;
            pos += counts[b];
            ends[b] = pos;
        }
    }

    if (entries.len <= 32) {
        var tmp: [32]Entry = undefined;
        var cur = starts;
        for (entries) |e| {
            const b: u5 = @intCast((e.hash >> s) & 31);
            tmp[cur[b]] = e;
            cur[b] += 1;
        }
        @memcpy(entries, tmp[0..entries.len]);
    } else {
        // In-place 32-way radix partition (American Flag Sort).
        var cur = starts;
        var rem = bm;
        while (rem != 0) {
            const b: u5 = @intCast(@ctz(rem));
            rem &= rem - 1;
            while (cur[b] < ends[b]) {
                const idx = cur[b];
                const e = entries[idx];
                const dst_b: u5 = @intCast((e.hash >> s) & 31);
                if (dst_b == b) {
                    cur[b] += 1;
                } else {
                    const dst = cur[dst_b];
                    entries[idx] = entries[dst];
                    entries[dst] = e;
                    cur[dst_b] = dst + 1;
                }
            }
        }
    }

    var slot: usize = 0;
    var rem = bm;
    while (rem != 0) : (slot += 1) {
        const b: u5 = @intCast(@ctz(rem));
        rem &= rem - 1;
        const sub = entries[starts[b]..ends[b]];
        if (sub.len == 1) {
            words[1 + 2 * slot] = sub[0].key;
            words[2 + 2 * slot] = sub[0].val;
            total_count.* += 1;
        } else {
            const h0 = sub[0].hash;
            var all_same = true;
            var best: usize = 0;
            for (1..sub.len) |j| {
                if (sub[j].hash != h0 or !keyEqual(sub[j].key, sub[0].key, is_kw)) {
                    all_same = false;
                    break;
                }
                if (sub[j].order > sub[best].order) best = j;
            }
            if (all_same) {
                words[1 + 2 * slot] = sub[best].key;
                words[2 + 2 * slot] = sub[best].val;
                total_count.* += 1;
            } else {
                words[1 + 2 * slot] = 0;
                words[2 + 2 * slot] = buildNode(sub, shift + 5, total_count, is_kw);
            }
        }
    }
    return node;
}

pub fn dissoc(m: Value, key: Value) Value {
    if (isSmall(m)) {
        const at = smallFind(m, key) orelse return m;
        const n = count(m);
        const out = smallMake(n - 1);
        var k: usize = 0;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            if (i == at) continue;
            v.set(out, 1 + 2 * k, v.get(m, 1 + 2 * i));
            v.set(out, 2 + 2 * k, v.get(m, 2 + 2 * i));
            k += 1;
        }
        return out;
    }
    var removed = false;
    const root = remove(rootOf(m), 0, ops.hash(key), key, &removed);
    if (!removed) return m;
    return make(count(m) - 1, root);
}

/// The node without the key, or nil when nothing is left.
fn remove(node: Value, shift: usize, h: u32, key: Value, removed: *bool) Value {
    if (!v.isObject(node)) return node;
    if (v.kindOf(node) == v.Kind.cnode) {
        const n = v.wordsOf(node);
        var i: usize = 0;
        while (i < n) : (i += 2) {
            if (!ops.equal(v.get(node, i), key)) continue;
            removed.* = true;
            if (n == 2) return v.nil;
            const out = v.newObject(v.Kind.cnode, n - 2);
            copyWords(out, 0, node, 0, i);
            copyWords(out, i, node, i + 2, n - i - 2);
            return out;
        }
        return node;
    }
    const bm = bitmapOf(node);
    const bit = bitAt(h, shift);
    if (bm & (@as(usize, 1) << bit) == 0) return node;
    const at = 1 + 2 * slotOf(bm, bit);
    const n = v.wordsOf(node);
    const k = v.get(node, at);
    var child = v.nil;
    if (k == 0) {
        child = remove(v.get(node, at + 1), shift + 5, h, key, removed);
        if (!removed.*) return node;
        if (v.isObject(child)) {
            const out = v.newObject(v.Kind.mnode, n);
            copyWords(out, 0, node, 0, n);
            v.set(out, at + 1, child);
            return out;
        }
    } else {
        if (!ops.equal(k, key)) return node;
        removed.* = true;
    }
    // The entry goes away.
    if (n == 3) return v.nil;
    const out = v.newObject(v.Kind.mnode, n - 2);
    v.setNum(out, 0, bm & ~(@as(usize, 1) << bit));
    copyWords(out, 1, node, 1, at - 1);
    copyWords(out, at, node, at + 2, n - at - 2);
    return out;
}

/// Calls `visit` with each key and value.
pub fn forEach(m: Value, ctx: anytype, comptime visit: fn (@TypeOf(ctx), Value, Value) void) void {
    if (isSmall(m)) {
        var i: usize = 0;
        while (i < count(m)) : (i += 1) visit(ctx, v.get(m, 1 + 2 * i), v.get(m, 2 + 2 * i));
        return;
    }
    walk(rootOf(m), ctx, visit);
}

fn walk(node: Value, ctx: anytype, comptime visit: fn (@TypeOf(ctx), Value, Value) void) void {
    if (!v.isObject(node)) return;
    if (v.kindOf(node) == v.Kind.cnode) {
        var i: usize = 0;
        while (i < v.wordsOf(node)) : (i += 2) visit(ctx, v.get(node, i), v.get(node, i + 1));
        return;
    }
    var i: usize = 1;
    while (i < v.wordsOf(node)) : (i += 2) {
        const k = v.get(node, i);
        if (k == 0) walk(v.get(node, i + 1), ctx, visit) else visit(ctx, k, v.get(node, i + 1));
    }
}
