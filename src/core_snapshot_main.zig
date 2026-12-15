//! A program of the build. It expands the core library and writes the state
//! that the expander has after it, then the core library compiled for the
//! machine of the macros (bytecode.zig), for clozy to embed (ADR 0010).
//! Usage: core-snapshot <expanded> <compiled>
const std = @import("std");
const expand = @import("expand.zig");
const ct = @import("ct.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) std.process.fatal("usage: core-snapshot <expanded> <compiled>", .{});
    const gpa = std.heap.c_allocator;
    var runner = ct.Runner.init(gpa, &.{});
    defer runner.deinit();
    const e = try expand.Expander.init(arena, &runner);
    e.expandCore(@embedFile("core.clj")) catch |err| std.process.fatal("{s}", .{e.describe(err)});
    var out: std.ArrayList(u8) = .empty;
    try e.writeCore(gpa, &out);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[1], .data = out.items });

    // What ct.Runner loads before the first macro of a program: the core
    // library and its macros, compiled as bytecode.
    const code = ct.compileCore(gpa, arena, runner.core, runner.defs.items) catch |err|
        std.process.fatal("cannot compile core library: {t}", .{err});
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = code });
}
