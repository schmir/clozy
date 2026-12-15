//! Persistent vector: a 32-way trie with a tail, as in Clojure. Nothing is
//! changed in place.
//!
//! A vector object has the words: count, shift, root, tail. The root is a
//! vnode, or nil when there are no nodes. The tail is a vnode with the last 1
//! to 32 values, or nil when the vector is empty. A branch holds children and
//! a leaf holds values. A node has only the children that exist.
const v = @import("val.zig");
const memory = @import("memory.zig");
const Value = v.Value;

pub const empty_words = 4;

pub inline fn count(vec: Value) usize {
    return v.getNum(vec, 0);
}

inline fn shiftOf(vec: Value) usize {
    return v.getNum(vec, 1);
}

inline fn rootOf(vec: Value) Value {
    return v.get(vec, 2);
}

inline fn tailOf(vec: Value) Value {
    return v.get(vec, 3);
}

inline fn nodeLen(node: Value) usize {
    return if (v.isObject(node)) v.wordsOf(node) else 0;
}

fn make(n: usize, shift: usize, root: Value, tail: Value) Value {
    const vec = v.newObjectRaw(v.Kind.vector, 4);
    v.setNum(vec, 0, n);
    v.setNum(vec, 1, shift);
    v.set(vec, 2, root);
    v.set(vec, 3, tail);
    return vec;
}

pub fn empty() Value {
    return make(0, 5, v.nil, v.nil);
}

fn tailOff(vec: Value) usize {
    const n = count(vec);
    if (n < 32) return 0;
    return ((n - 1) >> 5) << 5;
}

pub fn nth(vec: Value, i: usize) ?Value {
    if (i >= count(vec)) return null;
    const off = tailOff(vec);
    if (i >= off) return v.get(tailOf(vec), i - off);
    var node = rootOf(vec);
    var level = shiftOf(vec);
    while (level > 0) : (level -= 5) node = v.get(node, (i >> @intCast(level)) & 31);
    return v.get(node, i & 31);
}

/// A copy of `node` with room for `len` words: the first `keep` are the same.
fn copyNode(node: Value, keep: usize, len: usize) Value {
    const out = v.newObject(v.Kind.vnode, len);
    var i: usize = 0;
    while (i < keep) : (i += 1) v.set(out, i, v.get(node, i));
    return out;
}

/// A chain of branches from `level` down to a leaf, with `leaf` at the end.
fn newPath(level: usize, leaf: Value) Value {
    if (level == 0) return leaf;
    const node = v.newObject(v.Kind.vnode, 1);
    v.set(node, 0, newPath(level - 5, leaf));
    return node;
}

fn pushTail(count_: usize, level: usize, parent: Value, tail: Value) Value {
    const n = nodeLen(parent);
    const sub = ((count_ - 1) >> @intCast(level)) & 31;
    if (level == 5) {
        const out = copyNode(parent, n, if (sub < n) n else n + 1);
        v.set(out, sub, tail);
        return out;
    }
    if (sub < n) {
        const out = copyNode(parent, n, n);
        v.set(out, sub, pushTail(count_, level - 5, v.get(parent, sub), tail));
        return out;
    }
    const out = copyNode(parent, n, n + 1);
    v.set(out, n, newPath(level - 5, tail));
    return out;
}

pub fn conj(vec: Value, x: Value) Value {
    const n = count(vec);
    const tail = tailOf(vec);
    const tlen = nodeLen(tail);
    if (tlen < 32) {
        const nt = copyNode(tail, tlen, tlen + 1);
        v.set(nt, tlen, x);
        return make(n + 1, shiftOf(vec), rootOf(vec), nt);
    }
    // The tail is full: it goes into the tree.
    const nt = v.newObject(v.Kind.vnode, 1);
    v.set(nt, 0, x);
    const root = rootOf(vec);
    const shift = shiftOf(vec);
    // The root is full when the tree has no room for another leaf.
    if ((n >> 5) > (@as(usize, 1) << @intCast(shift))) {
        const new_root = v.newObject(v.Kind.vnode, 2);
        v.set(new_root, 0, root);
        v.set(new_root, 1, newPath(shift, tail));
        return make(n + 1, shift + 5, new_root, nt);
    }
    const new_root = if (v.isObject(root)) pushTail(n, shift, root, tail) else blk: {
        const r = v.newObject(v.Kind.vnode, 1);
        v.set(r, 0, tail);
        break :blk r;
    };
    return make(n + 1, shift, new_root, nt);
}

fn assocNode(level: usize, node: Value, i: usize, x: Value) Value {
    const out = copyNode(node, nodeLen(node), nodeLen(node));
    if (level == 0) {
        v.set(out, i & 31, x);
    } else {
        const sub = (i >> @intCast(level)) & 31;
        v.set(out, sub, assocNode(level - 5, v.get(node, sub), i, x));
    }
    return out;
}

/// Replace the value at `i` (0 <= i <= count). Index `count` appends.
pub fn assoc(vec: Value, i: usize, x: Value) ?Value {
    const n = count(vec);
    if (i == n) return conj(vec, x);
    if (i > n) return null;
    const off = tailOff(vec);
    if (i >= off) {
        const tail = tailOf(vec);
        const nt = copyNode(tail, nodeLen(tail), nodeLen(tail));
        v.set(nt, i - off, x);
        return make(n, shiftOf(vec), rootOf(vec), nt);
    }
    return make(n, shiftOf(vec), assocNode(shiftOf(vec), rootOf(vec), i, x), tailOf(vec));
}

fn copyIntoNode(node: Value, items: []const Value) void {
    const dest: [*]Value = @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(node)) + 8)));
    @memcpy(dest[0..items.len], items);
}

/// A vector of the items, built in one go: each node is made once, with its
/// final size. `conj` in a loop makes a new tail for each item, which is
/// about 300 bytes of garbage for an item, and a native loop cannot collect.
pub fn fromSlice(items: []const Value) Value {
    if (items.len == 0) return empty();
    if (items.len <= 32) {
        // All the items fit in the tail.
        const tail = v.newObjectRaw(v.Kind.vnode, items.len);
        copyIntoNode(tail, items);
        return make(items.len, 5, v.nil, tail);
    }
    const n = items.len;
    // The tail has the last 1 to 32 items, and the leaves of the tree the rest.
    const tail_off = ((n - 1) >> 5) << 5;
    const tail = v.newObjectRaw(v.Kind.vnode, n - tail_off);
    copyIntoNode(tail, items[tail_off..]);
    const leaves = tail_off >> 5;
    // The nodes of one level, in a list that is garbage afterwards.
    var level = v.newObjectRaw(v.Kind.vnode, leaves);
    for (0..leaves) |i| {
        const leaf = v.newObjectRaw(v.Kind.vnode, 32);
        copyIntoNode(leaf, items[(i << 5)..][0..32]);
        v.set(level, i, leaf);
    }
    // The root is the first branch, and then more branches, until one is left.
    // `shift` is the smallest one, in steps of 5, that has room for the leaves.
    var count_ = leaves;
    var shift: usize = 5;
    while (true) {
        const parents = (count_ + 31) >> 5;
        const next = v.newObjectRaw(v.Kind.vnode, parents);
        const level_ptr: [*]const Value = @ptrCast(@alignCast(memory.constPtr(@as(usize, @intCast(level)) + 8)));
        for (0..parents) |p| {
            const first = p << 5;
            const len = @min(32, count_ - first);
            const node = v.newObjectRaw(v.Kind.vnode, len);
            copyIntoNode(node, level_ptr[first..][0..len]);
            v.set(next, p, node);
        }
        level = next;
        count_ = parents;
        if (count_ == 1) break;
        shift += 5;
    }
    return make(n, shift, v.get(level, 0), tail);
}

/// A growing list of values in the heap, for a native loop that does not know
/// how many items come. `finish` makes the vector. The list that was outgrown
/// is garbage, 2 words for each item at most.
pub const Buf = struct {
    obj: Value,
    cap: usize,
    len: usize = 0,

    pub fn init(cap_: usize) Buf {
        const cap = @max(cap_, 32);
        return .{ .obj = v.newObjectRaw(v.Kind.vnode, cap), .cap = cap };
    }

    fn items(b: *const Buf) [*]Value {
        return @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(b.obj)) + 8)));
    }

    pub fn push(b: *Buf, x: Value) void {
        if (b.len == b.cap) {
            const cap = b.cap * 2;
            const bigger = v.newObjectRaw(v.Kind.vnode, cap);
            const dest: [*]Value = @ptrCast(@alignCast(memory.ptr(@as(usize, @intCast(bigger)) + 8)));
            @memcpy(dest[0..b.len], b.items()[0..b.len]);
            b.obj = bigger;
            b.cap = cap;
        }
        b.items()[b.len] = x;
        b.len += 1;
    }

    pub fn slice(b: *const Buf) []const Value {
        return b.items()[0..b.len];
    }

    pub fn finish(b: *const Buf) Value {
        return fromSlice(b.slice());
    }
};
