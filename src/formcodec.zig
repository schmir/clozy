//! Forms as bytes, for code that goes between the compiler and a program:
//! the results of macros (ct.zig) and the requests of load-file. The bytes
//! are the ones that the runtime reads and writes (see rt/hostops.zig and
//! rt/hostcall.zig).
const std = @import("std");
const Allocator = std.mem.Allocator;
const reader = @import("reader.zig");
const Form = reader.Form;
const L = @import("rt/layout.zig");
const Tag = @import("rt/hostops.zig").Tag;

pub const EncodeError = error{IntegerTooBig} || Allocator.Error;

pub fn encode(gpa: Allocator, out: *std.ArrayList(u8), f: Form) EncodeError!void {
    switch (f) {
        .nil => try out.append(gpa, Tag.nil),
        .bool => |b| try out.append(gpa, if (b) Tag.true_ else Tag.false_),
        .int => |n| {
            if (n > L.fix_max or n < L.fix_min) return error.IntegerTooBig;
            try out.append(gpa, Tag.int);
            try out.appendSlice(gpa, &std.mem.toBytes(n));
        },
        .float => |x| {
            try out.append(gpa, Tag.float);
            try out.appendSlice(gpa, &std.mem.toBytes(x));
        },
        .string => |s| try encodeText(gpa, out, Tag.string, s),
        .keyword => |s| try encodeText(gpa, out, Tag.keyword, s),
        .symbol => |s| try encodeText(gpa, out, Tag.symbol, s),
        .list => |items| try encodeItems(gpa, out, Tag.list, items),
        .vector => |items| try encodeItems(gpa, out, Tag.vector, items),
        .set => |items| try encodeItems(gpa, out, Tag.set, items),
        .map => |items| {
            try out.append(gpa, Tag.map);
            try out.appendSlice(gpa, &std.mem.toBytes(@as(u32, @intCast(items.len / 2))));
            for (items) |x| try encode(gpa, out, x);
        },
    }
}

fn encodeText(gpa: Allocator, out: *std.ArrayList(u8), tag: u8, s: []const u8) Allocator.Error!void {
    try out.append(gpa, tag);
    try out.appendSlice(gpa, &std.mem.toBytes(@as(u32, @intCast(s.len))));
    try out.appendSlice(gpa, s);
}

fn encodeItems(gpa: Allocator, out: *std.ArrayList(u8), tag: u8, items: []const Form) EncodeError!void {
    try out.append(gpa, tag);
    try out.appendSlice(gpa, &std.mem.toBytes(@as(u32, @intCast(items.len))));
    for (items) |x| try encode(gpa, out, x);
}

pub const DecodeError = error{ BadBytes, NotCode } || Allocator.Error;

pub const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn byte(r: *Reader) DecodeError!u8 {
        if (r.at >= r.bytes.len) return error.BadBytes;
        defer r.at += 1;
        return r.bytes[r.at];
    }

    fn len(r: *Reader) DecodeError!usize {
        if (r.at + 4 > r.bytes.len) return error.BadBytes;
        defer r.at += 4;
        return std.mem.readInt(u32, r.bytes[r.at..][0..4], .little);
    }

    fn take(r: *Reader, n: usize) DecodeError![]const u8 {
        if (r.at + n > r.bytes.len) return error.BadBytes;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }
};

/// The form that the bytes stand for. Strings are copied into `arena`. A
/// value that is not code (a function, for example) is `error.NotCode`.
pub fn decode(arena: Allocator, r: *Reader) DecodeError!Form {
    return decodeMode(arena, r, true);
}

/// The form that the bytes stand for. Strings, keywords, and symbols are
/// slices of `r.bytes`, not copies, so `r.bytes` must live as long as the
/// form. A value that is not code (a function, for example) is
/// `error.NotCode`.
pub fn decodeBorrowed(arena: Allocator, r: *Reader) DecodeError!Form {
    return decodeMode(arena, r, false);
}

fn decodeText(arena: Allocator, r: *Reader, comptime copy_text: bool) DecodeError![]const u8 {
    const s = try r.take(try r.len());
    return if (copy_text) arena.dupe(u8, s) else s;
}

fn decodeMode(arena: Allocator, r: *Reader, comptime copy_text: bool) DecodeError!Form {
    switch (try r.byte()) {
        Tag.nil => return .nil,
        Tag.false_ => return .{ .bool = false },
        Tag.true_ => return .{ .bool = true },
        Tag.int => return .{ .int = std.mem.readInt(i64, (try r.take(8))[0..8], .little) },
        Tag.float => return .{ .float = @bitCast(std.mem.readInt(u64, (try r.take(8))[0..8], .little)) },
        Tag.string => return .{ .string = try decodeText(arena, r, copy_text) },
        Tag.keyword => return .{ .keyword = try decodeText(arena, r, copy_text) },
        Tag.symbol => return .{ .symbol = try decodeText(arena, r, copy_text) },
        Tag.list => return .{ .list = try decodeItems(arena, r, try r.len(), copy_text) },
        Tag.vector => return .{ .vector = try decodeItems(arena, r, try r.len(), copy_text) },
        Tag.set => return .{ .set = try decodeItems(arena, r, try r.len(), copy_text) },
        Tag.map => return .{ .map = try decodeItems(arena, r, 2 * try r.len(), copy_text) },
        else => return error.NotCode,
    }
}

fn decodeItems(arena: Allocator, r: *Reader, n: usize, comptime copy_text: bool) DecodeError![]const Form {
    const items = try arena.alloc(Form, n);
    for (items) |*item| item.* = try decodeMode(arena, r, copy_text);
    return items;
}

test "forms survive a round trip" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const forms = try reader.readAll(arena, "(a [1 \"two\" :three] {:k nil} #{:x 4} true (nested (list)))");
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try encode(std.testing.allocator, &bytes, forms[0]);
    var r: Reader = .{ .bytes = bytes.items };
    const back = try decode(arena, &r);
    var again: std.ArrayList(u8) = .empty;
    defer again.deinit(std.testing.allocator);
    try encode(std.testing.allocator, &again, back);
    try std.testing.expectEqualSlices(u8, bytes.items, again.items);

    // Borrowed decode produces the same form and slices straight into `bytes`.
    var r2: Reader = .{ .bytes = bytes.items };
    const borrowed = try decodeBorrowed(arena, &r2);
    const base = @intFromPtr(bytes.items.ptr);
    const end = base + bytes.items.len;
    const sym_ptr = @intFromPtr(borrowed.list[0].symbol.ptr);
    try std.testing.expect(sym_ptr >= base and sym_ptr < end);
    var again2: std.ArrayList(u8) = .empty;
    defer again2.deinit(std.testing.allocator);
    try encode(std.testing.allocator, &again2, borrowed);
    try std.testing.expectEqualSlices(u8, bytes.items, again2.items);
}
