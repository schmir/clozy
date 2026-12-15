//! Errors and exceptions. An exception is a value that the program throws. The
//! VM unwinds its frames to the nearest `try`, and gives the value to its
//! handler. A runtime error is a map, as in the first VM:
//!   {:type :runtime-error :error :TypeMismatch :message "TypeMismatch"}
//! An error that the program cannot handle (no memory) is `heap.fatal`.
const std = @import("std");
const v = @import("val.zig");
const hamt = @import("hamt.zig");

extern fn host_throw(value: u64) void;

pub fn throwValue(x: v.Value) noreturn {
    host_throw(x);
    unreachable;
}

/// Throw a runtime error. The text before a colon is the name of the error.
pub fn fatal(message: []const u8) noreturn {
    const name = if (std.mem.indexOfScalar(u8, message, ':')) |at| message[0..at] else message;
    var m = hamt.empty();
    m = hamt.assoc(m, v.keyword("type"), v.keyword("runtime-error"));
    m = hamt.assoc(m, v.keyword("error"), v.keyword(name));
    m = hamt.assoc(m, v.keyword("message"), v.newString(message));
    throwValue(m);
}

/// Throw the error of a host function: its name, and the path that it is about (or nil).
/// As in `fatal`, the text before a colon is the name, and all of the text is the message.
pub fn failure(text: []const u8, detail: v.Value) noreturn {
    const name_ = if (std.mem.indexOfScalar(u8, text, ':')) |at| text[0..at] else text;
    var m = hamt.empty();
    m = hamt.assoc(m, v.keyword("type"), v.keyword("runtime-error"));
    m = hamt.assoc(m, v.keyword("error"), v.keyword(name_));
    m = hamt.assoc(m, v.keyword("message"), v.newString(text));
    if (detail != v.nil) m = hamt.assoc(m, v.keyword("path"), detail);
    throwValue(m);
}
