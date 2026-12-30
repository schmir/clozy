//! Interactive REPL for clozy.
//!
//! Designed to stay simple and work cleanly behind `rlwrap` (which runs clozy
//! on a pseudo-terminal, so `isatty(0)` is true). Prompts are printed only when
//! stdin is a terminal; piped input prints only evaluated results and errors.
const std = @import("std");
const sys = @import("sys.zig");
const reader = @import("reader.zig");
const expand = @import("expand.zig");
const ct = @import("ct.zig");
const vm = @import("vm.zig");
const vmrun = @import("vmrun.zig");
const vmhost = @import("vmhost.zig");
const ops = @import("rt/ops.zig");
const rt_val = @import("rt/val.zig");
const rt_runtime = @import("rt/runtime.zig");

const core_src = @embedFile("core.clj");

pub const Session = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    cwd: []const u8,
    roots: []const []const u8,
    runner: ct.Runner,
    exp: *expand.Expander,
    machine: *vmrun.Machine,
    slot_1: u32,
    slot_2: u32,
    slot_3: u32,
    slot_e: u32,
    synced_loaded: usize = 0,
    // Do not print a nil value (for -e).
    quiet_nil: bool = false,

    pub fn create(gpa: std.mem.Allocator, cwd: []const u8, extra_roots: []const []const u8) !*Session {
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.gpa = gpa;
        s.arena = .init(gpa);
        errdefer s.arena.deinit();
        const a = s.arena.allocator();

        s.cwd = try a.dupe(u8, cwd);
        var roots: std.ArrayList([]const u8) = .empty;
        if (s.cwd.len > 0) try roots.append(a, s.cwd);
        for (extra_roots) |r| try roots.append(a, try a.dupe(u8, r));
        s.roots = roots.items;

        s.runner = ct.Runner.init(gpa, &.{});
        errdefer s.runner.deinit();
        s.exp = try expand.Expander.init(a, &s.runner);
        s.exp.cwd = s.cwd;
        s.exp.roots = s.roots;
        try s.exp.core(core_src);

        s.machine = try vmrun.Machine.create(gpa);
        errdefer s.machine.destroy();
        if (expand.core_code.len > 0) {
            const main_proto = try s.machine.loadBytecode(expand.core_code);
            if (s.machine.run(main_proto) != 0) return error.CoreInitFailed;
        } else {
            const main_proto = s.machine.compile(.{
                .forms = s.exp.out.items,
                .positions = s.exp.out_at.items,
                .cwd = s.cwd,
            }) orelse return error.CoreInitFailed;
            if (s.machine.run(main_proto) != 0) return error.CoreInitFailed;
        }
        s.machine.gen.interactive = true;
        s.machine.gen.cwd = s.cwd;
        s.machine.gen.spans = &s.exp.spans;

        s.slot_1 = try s.defineReplVar("*1", "clojure.core/*1");
        s.slot_2 = try s.defineReplVar("*2", "clojure.core/*2");
        s.slot_3 = try s.defineReplVar("*3", "clojure.core/*3");
        s.slot_e = try s.defineReplVar("*e", "clojure.core/*e");
        s.machine.gen.program_globals = s.machine.gen.global_count;
        s.synced_loaded = 0;
        try s.syncSharedNamespaces();
        return s;
    }

    pub fn destroy(s: *Session) void {
        s.machine.destroy();
        s.runner.deinit();
        s.arena.deinit();
        s.gpa.destroy(s);
    }

    fn defineReplVar(s: *Session, short: []const u8, full: []const u8) !u32 {
        const slot = try s.machine.defineGlobal(full, vm.nil);
        try s.exp.defineCoreGlobal(short, full);
        try s.machine.gen.own.put(s.machine.gen.arena, full, {});
        return slot;
    }

    fn syncSharedNamespaces(s: *Session) !void {
        const a = s.arena.allocator();
        const loaded = s.exp.loaded.items;
        const shared = try a.alloc([]const u8, 1 + loaded.len);
        shared[0] = "clojure.core";
        @memcpy(shared[1..], loaded);
        s.machine.gen.shared_ns = shared;
        s.synced_loaded = loaded.len;
    }

    /// Read, expand, compile, evaluate, and print every top-level form in `src`.
    /// Stops at the first compile or runtime error in `src` (the session stays live).
    /// Returns false when there was an error.
    pub fn evalInput(s: *Session, src: []const u8) bool {
        s.exp.where = null;
        s.exp.message = "";
        const top = s.exp.read("repl", src) catch |err| {
            writeErrFmt(s.gpa, "compile error: {s}\n", .{s.exp.describe(err)});
            return false;
        };
        for (top.forms, top.starts) |form, start| {
            if (!s.evalOne(src, form, start)) return false;
        }
        return true;
    }

    fn evalOne(s: *Session, src: []const u8, form: reader.Form, start: usize) bool {
        const cp = s.exp.checkpoint();
        const step = s.exp.replForm("repl", src, form, start) catch |err| {
            writeErrFmt(s.gpa, "compile error: {s}\n", .{s.exp.describe(err)});
            return false;
        };
        const value: vm.Value = blk: {
            if (step.forms.len == 0) break :blk vm.nil;
            const proto = s.machine.compileRepl(step.forms, step.positions) orelse {
                s.exp.rollback(cp);
                writeErrFmt(s.gpa, "compile error: {s}\n", .{s.machine.failureText()});
                return false;
            };
            for (step.forms, step.namespaces) |f, ns| {
                if (ns == null) {
                    if (expand.definedName(f)) |name| {
                        s.machine.gen.own.put(s.machine.gen.arena, name, {}) catch {};
                    }
                }
            }
            s.machine.gen.program_globals = s.machine.gen.global_count;
            if (s.exp.loaded.items.len != s.synced_loaded) {
                s.syncSharedNamespaces() catch {};
            }
            switch (s.machine.eval(proto)) {
                .value => |v| break :blk if (step.returns_nil) vm.nil else v,
                .thrown => |x| {
                    // A library that did not finish loading must load again on the next require.
                    if (s.exp.loaded.items.len != cp.loaded_len) {
                        s.exp.unload(cp);
                        s.syncSharedNamespaces() catch {};
                    }
                    s.machine.vm.globals[s.slot_e] = x;
                    printUncaught(x);
                    return false;
                },
                .waits => {
                    writeErr("error: thread blocked\n");
                    return false;
                },
            }
        };
        s.machine.vm.globals[s.slot_3] = s.machine.vm.globals[s.slot_2];
        s.machine.vm.globals[s.slot_2] = s.machine.vm.globals[s.slot_1];
        s.machine.vm.globals[s.slot_1] = value;
        if (!(s.quiet_nil and value == vm.nil)) printValue(s, value);
        return true;
    }
};

/// Run the interactive read-eval-print loop on stdin/stdout until EOF.
pub fn loop(s: *Session) !u8 {
    const is_tty = sys.isTty(0);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(s.gpa);
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(s.gpa);

    while (true) {
        if (is_tty) {
            if (buf.items.len == 0) {
                writeOut(s.exp.currentNamespace());
                writeOut("=> ");
            } else {
                writeOut("... ");
            }
        }
        const got = readLine(s.gpa, &line) catch return 1;
        if (!got) {
            if (buf.items.len > 0) {
                const src = try s.arena.allocator().dupe(u8, buf.items);
                _ = s.evalInput(src);
            }
            if (is_tty) writeOut("\n");
            return 0;
        }
        try buf.appendSlice(s.gpa, line.items);
        switch (checkComplete(s.gpa, buf.items)) {
            .incomplete => continue,
            .empty => {
                buf.clearRetainingCapacity();
                continue;
            },
            .ready => {
                const src = try s.arena.allocator().dupe(u8, buf.items);
                buf.clearRetainingCapacity();
                _ = s.evalInput(src);
            },
        }
    }
}

/// Evaluate each expression in order, print the values that are not nil, and
/// return the exit code: 1 at the first error.
pub fn evalAll(s: *Session, exprs: []const []const u8) !u8 {
    s.quiet_nil = true;
    for (exprs) |e| {
        const src = try s.arena.allocator().dupe(u8, e);
        if (!s.evalInput(src)) return 1;
    }
    return 0;
}

const Complete = enum { incomplete, empty, ready };

fn checkComplete(gpa: std.mem.Allocator, src: []const u8) Complete {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var err_pos: usize = 0;
    const top = reader.readTop(scratch.allocator(), src, &err_pos, null) catch |err| switch (err) {
        error.UnexpectedEof => return .incomplete,
        else => return .ready,
    };
    return if (top.forms.len == 0) .empty else .ready;
}

/// Read one line from stdin, keeping the trailing '\n'. Returns false on EOF
/// when no bytes were read.
fn readLine(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !bool {
    out.clearRetainingCapacity();
    var b: [1]u8 = undefined;
    while (true) {
        const n = try sys.read(0, &b);
        if (n == 0) return out.items.len > 0;
        try out.append(gpa, b[0]);
        if (b[0] == '\n') return true;
    }
}

/// Print a result as pr-str does. The call runs in the VM, because a type with
/// a print method of its own (a lazy sequence, for one) needs it.
fn printValue(s: *Session, v: vm.Value) void {
    switch (vm.callGlobal(&s.machine.vm, "clojure.core/%repl-print", &.{v})) {
        .value => |text| {
            writeOut(rt_val.stringBytes(text));
            writeOut("\n");
        },
        .thrown => |x| printUncaught(x),
        .waits => writeErr("error: thread blocked\n"),
    }
}

fn printUncaught(x: vm.Value) void {
    const text = rt_val.stringBytes(rt_runtime.rt_describe(x));
    writeErr(text);
    writeErr("\n");
    vm.printTrace(writeErr);
}

fn writeOut(bytes: []const u8) void {
    if (vmhost.capture) |out| {
        out.appendSlice(vmhost.allocator, bytes) catch {};
        return;
    }
    sys.writeAll(1, bytes) catch {};
}

fn writeErr(bytes: []const u8) void {
    if (vmhost.capture_err) |out| {
        out.appendSlice(vmhost.allocator, bytes) catch {};
        return;
    }
    if (vmhost.capture) |out| {
        out.appendSlice(vmhost.allocator, bytes) catch {};
        return;
    }
    sys.writeAll(2, bytes) catch {};
}

fn writeErrFmt(gpa: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(gpa, fmt, args) catch return;
    defer gpa.free(msg);
    writeErr(msg);
}

// ---- Tests ----

fn runReplLines(lines: []const []const u8) !struct { out: []u8, err: []u8 } {
    const gpa = std.testing.allocator;
    try vmhost.init(.{});
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(vmhost.allocator);
    var err_out: std.ArrayList(u8) = .empty;
    defer err_out.deinit(vmhost.allocator);
    vmhost.capture = &out;
    vmhost.capture_err = &err_out;
    defer {
        vmhost.capture = null;
        vmhost.capture_err = null;
    }
    const cwd = try sys.getcwd(gpa);
    defer gpa.free(cwd);
    const s = try Session.create(gpa, cwd, &.{});
    defer s.destroy();
    for (lines) |line| {
        const src = try s.arena.allocator().dupe(u8, line);
        _ = s.evalInput(src);
    }
    const out_copy = try gpa.dupe(u8, out.items);
    errdefer gpa.free(out_copy);
    const err_copy = try gpa.dupe(u8, err_out.items);
    return .{ .out = out_copy, .err = err_copy };
}

test "repl evaluates expressions, definitions, redefinitions, and *1/*2/*3/*e" {
    const res = try runReplLines(&.{
        "(+ 1 2)",
        "(def x 10)",
        "(defn f [n] (+ n x))",
        "(defn g [n] (f n))",
        "(g 5)",
        "(defn f [n] (* n 100))",
        "(g 5)",
        "[*1 *2 *3]",
        "(/ 1 0)",
        "(:error *e)",
    });
    defer std.testing.allocator.free(res.out);
    defer std.testing.allocator.free(res.err);
    try std.testing.expectEqualStrings(
        "3\n10\n#<fn>\n#<fn>\n15\n#<fn>\n500\n[500 #<fn> 15]\n:DivideByZero\n",
        res.out,
    );
    try std.testing.expectEqualStrings("error: DivideByZero\n  at repl:1:1\n", res.err);
}

test "repl handles namespaces, require, macros, and error recovery" {
    const res = try runReplLines(&.{
        "(ns my.app (:require [clojure.set :as s]))",
        "(s/union #{1 2} #{2 3})",
        "::kw",
        "(defmacro twice [x] `(+ ~x ~x))",
        "(twice 21)",
        "(ns bad (:import foo))",
        "::still-here",
        "(def bad (+ 1 (recur)))",
        "(+ 40 2)",
    });
    defer std.testing.allocator.free(res.out);
    defer std.testing.allocator.free(res.err);
    try std.testing.expectEqualStrings(
        "nil\n#{1 2 3}\n:my.app/kw\nnil\n42\n:my.app/still-here\n42\n",
        res.out,
    );
    try std.testing.expectEqualStrings(
        "compile error: repl:1:9: Unsupported: (:import ...) is not supported in ns\n" ++
            "compile error: repl:1:1: RecurNotTail\n",
        res.err,
    );
}

test "checkComplete distinguishes incomplete, empty, and ready inputs" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(Complete.empty, checkComplete(gpa, "   ; comment\n"));
    try std.testing.expectEqual(Complete.incomplete, checkComplete(gpa, "(defn f [x]\n"));
    try std.testing.expectEqual(Complete.incomplete, checkComplete(gpa, "\"unclosed\n"));
    try std.testing.expectEqual(Complete.ready, checkComplete(gpa, "(defn f [x]\n  (+ x 1))\n"));
    try std.testing.expectEqual(Complete.ready, checkComplete(gpa, ")"));
}
