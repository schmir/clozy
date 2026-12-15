//! The values that pass between a program and the host (see rt/hostops.zig):
//! the arguments and the result of a call of a host function. They are plain
//! trees, made for one call and then dropped, so they need no sharing.
const std = @import("std");

pub const Value = union(enum) {
    nil,
    bool: bool,
    int: i64,
    float: f64,
    string: []const u8,
    keyword: []const u8,
    vector: []const Value,
    /// Keys and values, one after the other.
    map: []const Value,

    pub fn truthy(v: Value) bool {
        return switch (v) {
            .nil => false,
            .bool => |b| b,
            else => true,
        };
    }

    /// Append the printed form. With `readable`, strings are quoted. The
    /// items of a collection are always readable.
    pub fn print(v: Value, gpa: std.mem.Allocator, out: *std.ArrayList(u8), readable: bool) error{OutOfMemory}!void {
        switch (v) {
            .nil => try out.appendSlice(gpa, "nil"),
            .bool => |b| try out.appendSlice(gpa, if (b) "true" else "false"),
            .int => |i| try out.print(gpa, "{d}", .{i}),
            .float => |f| try out.print(gpa, "{d}", .{f}),
            .string => |s| if (readable) {
                try out.append(gpa, '"');
                for (s) |c| switch (c) {
                    '"' => try out.appendSlice(gpa, "\\\""),
                    '\\' => try out.appendSlice(gpa, "\\\\"),
                    '\n' => try out.appendSlice(gpa, "\\n"),
                    '\t' => try out.appendSlice(gpa, "\\t"),
                    '\r' => try out.appendSlice(gpa, "\\r"),
                    else => try out.append(gpa, c),
                };
                try out.append(gpa, '"');
            } else try out.appendSlice(gpa, s),
            .keyword => |s| try out.print(gpa, ":{s}", .{s}),
            .vector => |items| {
                try out.append(gpa, '[');
                for (items, 0..) |x, i| {
                    if (i > 0) try out.append(gpa, ' ');
                    try x.print(gpa, out, true);
                }
                try out.append(gpa, ']');
            },
            .map => |items| {
                try out.append(gpa, '{');
                var i: usize = 0;
                while (i + 1 < items.len) : (i += 2) {
                    if (i > 0) try out.appendSlice(gpa, ", ");
                    try items[i].print(gpa, out, true);
                    try out.append(gpa, ' ');
                    try items[i + 1].print(gpa, out, true);
                }
                try out.append(gpa, '}');
            },
        }
    }
};

test "printing" {
    const a = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const v: Value = .{ .vector = &.{ .{ .int = 1 }, .{ .string = "a\"b" }, .{ .map = &.{ .{ .keyword = "k" }, .nil } } } };
    try v.print(a, &out, false);
    try std.testing.expectEqualStrings("[1 \"a\\\"b\" {:k nil}]", out.items);
}
