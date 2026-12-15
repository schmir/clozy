//! The runtime stub. `clozy build` appends compiled VM bytecode (see
//! bytecode.zig) to a copy of this program. It has only the VM, the runtime,
//! and the bytecode loader — no reader, no code generator, no expander, and no
//! macros — so a packed program starts straight from bytecode and cannot
//! compile or eval code of its own.
//!
//! This file takes `std.process.Init.Minimal`, not `std.process.Init`, and no
//! code of the stub uses `std.Io`: `Init` makes the whole `Io.Threaded`, which
//! is 70 KB (see sys.zig).
const std = @import("std");
const payload = @import("payload.zig");
const bytecode = @import("bytecode.zig");
const sys = @import("sys.zig");

// The standard library prints a panic and does other debugging work with its own
// Io, which has every operation. The stub has a short panic handler, and no Io.
pub const panic = std.debug.FullPanic(stubPanic);
pub const std_options_debug_io: std.Io = std.Io.failing;
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = null;

fn stubPanic(message: []const u8, return_address: ?usize) noreturn {
    _ = return_address;
    sys.writeAll(2, "clozy-rt: panic: ") catch {};
    sys.writeAll(2, message) catch {};
    sys.writeAll(2, "\n") catch {};
    @trap();
}

pub fn main(init: std.process.Init.Minimal) !u8 {
    const gpa = std.heap.c_allocator;

    // The process exits as soon as main returns, so skip freeing allocations
    // and let the OS reclaim the address space.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const argv = try init.args.toSlice(arena.allocator());
    const argv0: []const u8 = if (argv.len > 0) argv[0] else "";

    // Main must not return an error: with no Io, the start code cannot report
    // it, and the process aborts without a message.
    const found = payload.extractSelf(gpa, argv0) catch |err| return switch (err) {
        error.Damaged, error.Truncated => bytecode.fail("clozy-rt: the program is damaged.\n"),
        else => failName("clozy-rt: cannot read the program: ", err),
    };
    const bytes = found orelse
        return bytecode.fail("clozy-rt: this is a runtime without a program. Use `clozy build` to attach one.\n");

    // The program gets the arguments after the name of the executable.
    const plain = try bytecode.plainArgs(arena.allocator(), if (argv.len > 0) argv[1..] else argv);
    return bytecode.run(gpa, bytes, .{
        .args = plain,
        .raw_environ = init.environ,
        .argv0 = argv0,
    }) catch |err| failName("clozy-rt: ", err);
}

/// Print the text and the name of the error, and give exit code 1.
fn failName(text: []const u8, err: anyerror) u8 {
    sys.writeAll(2, text) catch {};
    sys.writeAll(2, @errorName(err)) catch {};
    sys.writeAll(2, "\n") catch {};
    return 1;
}

// Only a debug build needs this: it can print a stack trace, and wants to know where the debug information is.
pub fn std_options_elf_debug_info_search_paths(exe_path: []const u8) std.debug.ElfFile.DebugInfoSearchPaths {
    _ = exe_path;
    return .none;
}
