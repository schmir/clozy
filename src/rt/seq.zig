//! Sequences. A list is a chain of cons objects that ends in nil. A vseq is a
//! view of a vector from an index. The empty sequence is nil.
const v = @import("val.zig");
const heap = @import("heap.zig");
const vec = @import("vec.zig");
const hamt = @import("hamt.zig");
const hset = @import("hset.zig");
const utf8 = @import("utf8.zig");
const Value = v.Value;

var the_empty_list: Value = 0;

/// The empty list. It is not nil: it is true, it prints as (), and it is
/// equal to an empty vector.
pub fn emptyList() Value {
    if (the_empty_list == 0) {
        the_empty_list = v.newObject(v.Kind.empty_list, 1);
        heap.addVarRoot((&the_empty_list)[0..1]);
    }
    return the_empty_list;
}

pub fn cons(x: Value, rest: Value) Value {
    const c = v.newObjectRaw(v.Kind.cons, 2);
    v.set(c, 0, x);
    v.set(c, 1, rest);
    return c;
}

fn vseq(vector: Value, index: usize) Value {
    const s = v.newObject(v.Kind.vseq, 2);
    v.set(s, 0, vector);
    v.setNum(s, 1, index);
    return s;
}

/// The list of the items of a vector, in order. Nil when there are none.
pub fn listOfVector(items: Value) Value {
    var out = v.nil;
    var i = vec.count(items);
    while (i > 0) {
        i -= 1;
        out = cons(vec.nth(items, i).?, out);
    }
    return out;
}

/// The list of the items of a slice, in order. Nil when there are none.
pub fn listOfSlice(items: []const Value) Value {
    var out = v.nil;
    var i = items.len;
    while (i > 0) {
        i -= 1;
        out = cons(items[i], out);
    }
    return out;
}

fn addMember(items: *vec.Buf, x: Value) void {
    items.push(x);
}

fn addPair(c: *vec.Buf, key: Value, val: Value) void {
    c.push(vec.fromSlice(&.{ key, val }));
}

/// The sequence of a value: nil when it has no items.
pub fn seqOf(x: Value) Value {
    if (!v.isObject(x)) return v.nil;
    switch (v.kindOf(x)) {
        v.Kind.cons, v.Kind.vseq => return x,
        v.Kind.empty_list => return v.nil,
        v.Kind.vector => return if (vec.count(x) == 0) v.nil else vseq(x, 0),
        v.Kind.map => {
            var c = vec.Buf.init(hamt.count(x));
            hamt.forEach(x, &c, addPair);
            return listOfSlice(c.slice());
        },
        v.Kind.set => {
            var items = vec.Buf.init(hset.count(x));
            hset.forEach(x, &items, addMember);
            return listOfSlice(items.slice());
        },
        v.Kind.string => {
            // One string for each character (see utf8.zig).
            const bytes = v.stringBytes(x);
            if (bytes.len == 0) return v.nil;
            var items = vec.Buf.init(bytes.len);
            var i: usize = 0;
            while (i < bytes.len) {
                const n = utf8.charLen(bytes[i..]);
                items.push(v.newString(bytes[i..][0..n]));
                i += n;
            }
            return listOfSlice(items.slice());
        },
        else => return v.nil,
    }
}

/// Is this a value that `seqOf` can turn into a sequence?
pub fn isSeqable(x: Value) bool {
    if (x == v.nil) return true;
    return switch (v.kindOf(x)) {
        v.Kind.cons, v.Kind.vseq, v.Kind.empty_list, v.Kind.vector, v.Kind.map, v.Kind.set, v.Kind.string => true,
        else => false,
    };
}

/// The first item of a sequence that `seqOf` gave.
pub fn first(s: Value) Value {
    if (s == v.nil) return v.nil;
    return switch (v.kindOf(s)) {
        v.Kind.cons => v.get(s, 0),
        v.Kind.vseq => vec.nth(v.get(s, 0), v.getNum(s, 1)).?,
        else => first(seqOf(s)),
    };
}

/// The sequence after the first item, or nil.
pub fn next(s: Value) Value {
    if (s == v.nil) return v.nil;
    return switch (v.kindOf(s)) {
        v.Kind.cons => seqOf(v.get(s, 1)),
        v.Kind.vseq => blk: {
            const i = v.getNum(s, 1) + 1;
            break :blk if (i < vec.count(v.get(s, 0))) vseq(v.get(s, 0), i) else v.nil;
        },
        else => next(seqOf(s)),
    };
}

/// Whether `x` has no items. Unlike `count`, it does not walk a list: a
/// sequence that `seqOf` gives always has a first item.
pub fn isEmpty(x: Value) bool {
    if (x == v.nil) return true;
    return switch (v.kindOf(x)) {
        v.Kind.cons, v.Kind.vseq => false,
        v.Kind.string => v.stringBytes(x).len == 0,
        else => count(x) == 0,
    };
}

pub fn count(x: Value) usize {
    if (x == v.nil) return 0;
    return switch (v.kindOf(x)) {
        v.Kind.vector => vec.count(x),
        v.Kind.map => hamt.count(x),
        v.Kind.set => hset.count(x),
        v.Kind.string => utf8.count(v.stringBytes(x)),
        v.Kind.cons, v.Kind.vseq => blk: {
            var n: usize = 0;
            var s = seqOf(x);
            while (s != v.nil) : (s = next(s)) n += 1;
            break :blk n;
        },
        else => 0,
    };
}
