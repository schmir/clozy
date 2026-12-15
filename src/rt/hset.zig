//! A set. It is an object with one word: a map from each member to true.
//! The members are in the keys, so the set has the speed of the map.
const v = @import("val.zig");
const hamt = @import("hamt.zig");
const Value = v.Value;

fn wrap(m: Value) Value {
    const s = v.newObject(v.Kind.set, 1);
    v.set(s, 0, m);
    return s;
}

/// The map inside a set.
pub inline fn members(s: Value) Value {
    return v.get(s, 0);
}

pub fn empty() Value {
    return wrap(hamt.empty());
}

pub inline fn count(s: Value) usize {
    return hamt.count(members(s));
}

pub fn contains(s: Value, x: Value) bool {
    return hamt.get(members(s), x) != null;
}

pub fn add(s: Value, x: Value) Value {
    if (contains(s, x)) return s;
    return wrap(hamt.assoc(members(s), x, v.true_));
}

pub fn remove(s: Value, x: Value) Value {
    if (!contains(s, x)) return s;
    return wrap(hamt.dissoc(members(s), x));
}

/// Calls `visit(ctx, member)` for each member.
pub fn forEach(s: Value, ctx: anytype, comptime visit: fn (@TypeOf(ctx), Value) void) void {
    const Adapter = struct {
        fn each(c: @TypeOf(ctx), key: Value, _: Value) void {
            visit(c, key);
        }
    };
    hamt.forEach(members(s), ctx, Adapter.each);
}
