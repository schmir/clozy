//! The functions of the runtime that its host (vmhost.zig, vm.zig) and the
//! builtins call by name. See layout.zig for the form of the values.
const std = @import("std");
const heap = @import("heap.zig");
const v = @import("val.zig");
const builtins = @import("builtins.zig");
const err = @import("err.zig");
const hamt = @import("hamt.zig");
const Value = v.Value;

comptime {
    // The exports of the other files of the runtime.
    _ = heap;
    _ = builtins;
}

/// A function object for the function number `code` (see layout.zig). The
/// builtin %closure-at makes one.
pub export fn rt_closure(code: u32, arity: u32, ncaptures: u32) Value {
    const f = v.newObject(v.Kind.function, 1 + ncaptures);
    v.set(f, 0, (@as(u64, arity) << 32) | code);
    return f;
}

/// (%defmacro name function). Macros run in the compiler (ct.zig), which
/// keeps their functions itself, so a program has nothing to do here.
pub export fn rt_defmacro(name: Value, f: Value) void {
    _ = name;
    _ = f;
}

/// Throw the error of a read of a global that has no value.
pub fn rt_undefined(name: []const u8) void {
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "UndefinedGlobal: {s}", .{name}) catch "UndefinedGlobal";
    err.fatal(text);
}

/// The text of a value, for a message about an uncaught exception: "error:
/// message" for a runtime error, else "uncaught: value". A string object.
pub fn rt_describe(x: Value) Value {
    if (v.isKind(x, v.Kind.map)) {
        if (hamt.get(x, v.keyword("message"))) |m| {
            if (v.isKind(m, v.Kind.string)) {
                const text = [_]Value{ v.newString("error: "), m };
                return @import("ops.zig").renderToString(&text, false, "", false);
            }
        }
    }
    const text = [_]Value{ v.newString("uncaught: "), x };
    return @import("ops.zig").renderToString(&text, true, "", false);
}
