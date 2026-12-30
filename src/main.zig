//! The compiler program: `clozy run` and `clozy build`. Packed programs
//! usually do not contain this code. They run on the runtime stub, see runtime_main.zig.
//! A program that is packed with `--with-compiler` is a copy of this program
//! with the payload attached. It runs the payload, and `load-file` can compile.
//!
//! It takes `std.process.Init.Minimal` and does not use `std.Io`, as the stub
//! does not: `Io.Threaded` imports about 70 functions of the system more, and
//! each import costs time when the program starts (ADR 0013).
const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const sys = @import("sys.zig");
const reader = @import("reader.zig");
const lang = @import("lang.zig");
const payload = @import("payload.zig");
const vmrun = @import("vmrun.zig");
const vmhost = @import("vmhost.zig");
const codec = @import("formcodec.zig");
const repl = @import("repl.zig");

// In a release, as in the stub: a short panic handler, and no Io for the
// debugging work of the standard library. A debug build keeps its stack traces.
const release = builtin.mode != .debug;
pub const panic = if (release) std.debug.FullPanic(releasePanic) else std.debug.FullPanic(std.debug.defaultPanic);
pub const std_options_debug_io: std.Io = if (release) std.Io.failing else std.Io.Threaded.global_single_threaded.io();
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = if (release) null else std.Io.Threaded.global_single_threaded;

fn releasePanic(message: []const u8, return_address: ?usize) noreturn {
    _ = return_address;
    sys.writeAll(2, "clozy: panic: ") catch {};
    sys.writeAll(2, message) catch {};
    sys.writeAll(2, "\n") catch {};
    @trap();
}

/// What `load-file` needs to compile a file while the program runs. The file
/// is compiled into the machine of the program, so it shares its globals.
const Loader = struct {
    gpa: std.mem.Allocator,
    cwd: []const u8,
    roots: []const []const u8,
    machine: *vmrun.Machine,
    /// The libraries that the program ran. A loaded file shares them.
    namespaces: []const []const u8,

    /// The `load_hook` of vmhost.zig: compile the file, and give the number
    /// of its init function. `request` is the vector `[path forms]` that
    /// `%load-module` was called with, as the bytes that `formcodec` reads.
    /// `forms` may be left out or nil.
    fn load(ctx: ?*anyopaque, request: []const u8) vmhost.LoadResult {
        const l: *Loader = @ptrCast(@alignCast(ctx.?));
        return l.loadFile(request) catch |err| .{ .fail = @errorName(err) };
    }

    fn loadFile(l: *Loader, request: []const u8) !vmhost.LoadResult {
        // The forms and names of the file live as long as the program: the
        // machine keeps them.
        const a = l.machine.gen.arena;
        try l.machine.ensureCompilerMeta();
        const namespaces = if (l.namespaces.len > 0) l.namespaces else l.machine.gen.shared_ns;
        if (l.cwd.len == 0) l.cwd = try sys.getcwd(a);
        var rd: codec.Reader = .{ .bytes = request };
        const args = try codec.decode(a, &rd);
        if (args != .vector or args.vector.len == 0 or args.vector.len > 2 or args.vector[0] != .string) return error.BadRequest;
        const path = args.vector[0].string;
        const prelude: []const reader.Form = if (args.vector.len == 2) switch (args.vector[1]) {
            .vector => |forms| forms,
            .nil => &.{},
            else => return error.BadRequest,
        } else &.{};
        const full = try std.fs.path.resolve(a, &.{ l.cwd, path });
        const src = sys.readFileAlloc(a, full, 64 * 1024 * 1024) catch |err|
            return .{ .fail = try std.fmt.allocPrint(a, "{t}: {s}", .{ err, path }) };
        var message: []const u8 = "";
        const expanded = lang.expandLoaded(l.gpa, a, src, prelude, namespaces, .{
            .main_path = full,
            .source_roots = l.roots,
            .cwd = l.cwd,
        }, &message) catch |err| {
            if (message.len > 0) return .{ .fail = try std.fmt.allocPrint(a, "CompileFailed: {s}", .{message}) };
            return .{ .fail = try std.fmt.allocPrint(a, "CompileFailed: {s}: {t}", .{ path, err }) };
        };
        l.machine.gen.cwd = l.cwd;
        l.machine.gen.spans = expanded.spans;
        const idx = l.machine.compileModule(expanded.forms, expanded.positions) orelse
            return .{ .fail = try std.fmt.allocPrint(a, "CompileFailed: {s}", .{l.machine.failureText()}) };
        return .{ .ok = idx };
    }
};

const usage =
    \\usage:
    \\  clozy run [-I dir]... <file.clj> [program-argument...]
    \\  clozy [-I dir]... <file.clj> [program-argument...]
    \\  clozy build <file.clj> -o <out> [-I dir]... [--with-compiler] [--target <platform> | --runtime <stub>]
    \\  clozy [-I dir]... [-e expression]...
    \\  clozy --version
    \\
    \\Every argument after the file goes to the program, so a file that starts
    \\with `#!/usr/bin/env clozy` runs as a script that takes arguments. A file
    \\named run, build or version needs `clozy run`.
    \\
    \\With -e, clozy evaluates each expression in order, prints each value
    \\that is not nil, and exits. It exits with 1 at the first error. Without
    \\-e or a file, it starts the repl.
    \\
    \\`require` finds the namespace my.lib in my/lib.clj, in the directory of the
    \\program file, in the root that the namespace of the program file implies,
    \\and in each -I directory. A program that is packed with --with-compiler
    \\does not keep the -I directories for the files that it loads.
    \\
    \\`build` uses the clozy-rt next to clozy, or clozy itself with
    \\--with-compiler. --target <platform> builds for another system with the
    \\stubs of a release: it uses <platform>/clozy-rt, or <platform>/clozy with
    \\--with-compiler, next to the directory of clozy. --runtime <stub> uses
    \\the stub at that path.
    \\
    \\Programs need a 64-bit POSIX system (x86-64 or ARM64), such as Linux,
    \\macOS, FreeBSD or OpenBSD.
    \\
;

/// Whether the arguments after the program name are only `-I dir` and
/// `-e expr` pairs, or nothing: then there is no file, and the short form
/// starts the repl.
fn onlyOptions(args: []const [:0]const u8) bool {
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const known = std.mem.eql(u8, args[i], "-I") or std.mem.eql(u8, args[i], "-e");
        if (!known or i + 1 >= args.len) return false;
    }
    return true;
}

pub fn main(init: std.process.Init.Minimal) !u8 {
    // The process exits as soon as main returns, so skip arena, map, and
    // Machine teardown on CLI exit paths and let the OS reclaim memory.
    const gpa = std.heap.c_allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const a = arena.allocator();

    const args = try init.args.toSlice(a);
    // A program that was packed with this program as its stub.
    const found = payload.extractSelf(gpa, if (args.len > 0) args[0] else "") catch |err| switch (err) {
        error.Damaged, error.Truncated => return vmrun.fail("clozy: the program is damaged.\n"),
        else => null,
    };
    if (found) |bytes| {
        return runPacked(gpa, init.environ, args, bytes);
    }
    if (args.len == 2 and (std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "-V") or std.mem.eql(u8, args[1], "version"))) {
        sys.writeAll(1, "clozy " ++ build_options.version ++ "\n") catch return 1;
        return 0;
    }
    // `clozy [-I dir]... [-e expr]...` with no file starts the repl.
    if (onlyOptions(args)) {
        const cwd = try sys.getcwd(a);
        var roots: std.ArrayList([]const u8) = .empty;
        var exprs: std.ArrayList([]const u8) = .empty;
        var i: usize = 1;
        while (i < args.len) {
            if (i + 1 < args.len and std.mem.eql(u8, args[i], "-I")) {
                try roots.append(a, try std.fs.path.resolveAlloc(a, &.{ cwd, args[i + 1] }));
                i += 2;
            } else if (i + 1 < args.len and std.mem.eql(u8, args[i], "-e")) {
                try exprs.append(a, args[i + 1]);
                i += 2;
            } else return vmrun.fail(usage);
        }
        try vmhost.init(.{ .raw_environ = init.environ });
        const session = try repl.Session.create(gpa, cwd, roots.items);
        var loader: Loader = .{
            .gpa = gpa,
            .cwd = cwd,
            .roots = session.roots,
            .machine = session.machine,
            .namespaces = &.{},
        };
        vmhost.load_hook = Loader.load;
        vmhost.load_ctx = &loader;
        if (exprs.items.len > 0) return repl.evalAll(session, exprs.items);
        return repl.loop(session);
    }
    if (args.len < 2) return vmrun.fail(usage);

    // `clozy run [-I dir]... file [arg...]`, or the short form
    // `clozy [-I dir]... file [arg...]` for a #! line. `clozy build file
    // [option...]` takes its options after the file.
    const is_build = std.mem.eql(u8, args[1], "build");
    const is_run = !is_build;
    const argv0 = args[0];

    const cwd = try sys.getcwd(a);
    var roots: std.ArrayList([]const u8) = .empty;
    var out_path: ?[]const u8 = null;
    var runtime_path: ?[]const u8 = null;
    var platform: ?[]const u8 = null;
    var with_compiler = false;
    var program_args: []const [:0]const u8 = &.{};
    var src_path: []const u8 = undefined;
    if (is_run) {
        var i: usize = if (std.mem.eql(u8, args[1], "run")) 2 else 1;
        while (i < args.len and std.mem.eql(u8, args[i], "-I")) {
            if (i + 1 >= args.len) return vmrun.fail(usage);
            try roots.append(a, try std.fs.path.resolveAlloc(a, &.{ cwd, args[i + 1] }));
            i += 2;
        }
        // Every argument after the file belongs to the program.
        if (i >= args.len or std.mem.startsWith(u8, args[i], "-")) return vmrun.fail(usage);
        src_path = args[i];
        program_args = args[i + 1 ..];
    } else {
        if (args.len < 3) return vmrun.fail(usage);
        src_path = args[2];
        var i: usize = 3;
        while (i < args.len) {
            const arg = args[i];
            if (i + 1 < args.len and std.mem.eql(u8, arg, "-I")) {
                try roots.append(a, try std.fs.path.resolveAlloc(a, &.{ cwd, args[i + 1] }));
                i += 2;
            } else if (i + 1 < args.len and std.mem.eql(u8, arg, "-o")) {
                out_path = args[i + 1];
                i += 2;
            } else if (i + 1 < args.len and std.mem.eql(u8, arg, "--runtime")) {
                runtime_path = args[i + 1];
                i += 2;
            } else if (i + 1 < args.len and std.mem.eql(u8, arg, "--target")) {
                platform = args[i + 1];
                i += 2;
            } else if (std.mem.eql(u8, arg, "--with-compiler")) {
                with_compiler = true;
                i += 1;
            } else return vmrun.fail(usage);
        }
    }
    if (is_build and out_path == null) return vmrun.fail(usage);
    if (platform != null and runtime_path != null) return vmrun.fail(usage);

    const src = sys.readFileAlloc(a, src_path, 64 * 1024 * 1024) catch |err|
        return vmrun.failFmt(gpa, "cannot read {s}: {t}\n", .{ src_path, err });
    const main_path = try std.fs.path.resolveAlloc(a, &.{ cwd, src_path });
    // The runtime is ready before the macros run: they use it too.
    // The environment map is created lazily by vmhost only if accessed.
    try vmhost.init(.{ .raw_environ = init.environ, .args = try vmrun.plainArgs(a, program_args) });
    var message: []const u8 = "";
    const expanded = lang.expandSource(gpa, a, src, .{ .main_path = main_path, .source_roots = roots.items, .cwd = cwd }, &message) catch |err| {
        if (message.len > 0) return vmrun.failFmt(gpa, "compile error: {s}\n", .{message});
        return vmrun.failFmt(gpa, "compile error: {t}\n", .{err});
    };
    const program: vmrun.Program = .{ .forms = expanded.forms, .positions = expanded.positions, .cwd = cwd, .own = expanded.own, .namespaces = expanded.namespaces, .spans = expanded.spans };

    if (is_run) return runProgram(gpa, cwd, roots.items, program);

    // A packed program cannot compile: load-file needs the compiler in the stub.
    if (!with_compiler and usesLoadFile(program.forms))
        _ = vmrun.fail("warning: the program uses load-file, which fails without --with-compiler\n");
    // Compile the program to portable bytecode now (catches compile errors at build time too).
    const bc = blk: {
        const m = try vmrun.Machine.create(gpa);
        const main_proto = m.compile(program) orelse return vmrun.failFmt(gpa, "compile error: {s}\n", .{m.failureText()});
        break :blk try m.encodeBytecode(
            a,
            main_proto,
            if (with_compiler) program.own else &.{},
            if (with_compiler) program.namespaces else &.{},
        );
    };

    // With the compiler, the stub is this program.
    const rt_path = if (runtime_path) |p|
        p
    else if (platform) |p|
        platformStub(gpa, a, argv0, p, with_compiler) catch |err| switch (err) {
            error.NoStub => return 1,
            else => |e| return e,
        }
    else if (with_compiler)
        try sys.executablePath(a, argv0)
    else
        try siblingRuntime(a, argv0);
    const runtime = sys.readFileAlloc(a, rt_path, 1024 * 1024 * 1024) catch |err|
        return vmrun.failFmt(gpa, "cannot read runtime {s}: {t}\n", .{ rt_path, err });
    const out = out_path.?;
    payload.pack(gpa, runtime, bc, out) catch |err|
        return vmrun.failFmt(gpa, "cannot write {s}: {t}\n", .{ out, err });
    return 0;
}

/// True if the program calls load-file: the code of it is in the forms.
fn usesLoadFile(forms: []const reader.Form) bool {
    for (forms) |f| if (mentions(f, "clojure.core/%load-module")) return true;
    return false;
}

fn mentions(f: reader.Form, name: []const u8) bool {
    return switch (f) {
        .symbol => |s| std.mem.eql(u8, s, name),
        .list, .vector, .map, .set => |items| for (items) |x| {
            if (mentions(x, name)) break true;
        } else false,
        else => false,
    };
}

/// Compile and run a program, with load-file. Gives the exit code.
fn runProgram(gpa: std.mem.Allocator, cwd: []const u8, roots: []const []const u8, program: vmrun.Program) !u8 {
    const m = try vmrun.Machine.create(gpa);
    const main_proto = m.compile(program) orelse return vmrun.failFmt(gpa, "compile error: {s}\n", .{m.failureText()});
    var loader: Loader = .{
        .gpa = gpa,
        .cwd = cwd,
        .roots = roots,
        .machine = m,
        .namespaces = program.namespaces,
    };
    vmhost.load_hook = Loader.load;
    vmhost.load_ctx = &loader;
    return m.run(main_proto);
}

/// Run the program that is attached to this executable (see `--with-compiler`).
/// It can load files, because this program has the compiler. Compiler metadata,
/// `environ`, and `cwd` are hydrated lazily on the first `load-file` or env access.
fn runPacked(gpa: std.mem.Allocator, raw_environ: std.process.Environ, args: []const [:0]const u8, bytes: []const u8) !u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const a = arena.allocator();
    try vmhost.init(.{
        .raw_environ = raw_environ,
        .args = try vmrun.plainArgs(a, if (args.len > 0) args[1..] else args),
        .argv0 = if (args.len > 0) args[0] else "",
    });
    const m = try vmrun.Machine.create(gpa);
    const main_proto = m.loadBytecodeLazy(bytes) catch |err| switch (err) {
        error.Damaged => return vmrun.fail("clozy: the program is damaged.\n"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    var loader: Loader = .{
        .gpa = gpa,
        .cwd = "",
        .roots = &.{},
        .machine = m,
        .namespaces = &.{},
    };
    vmhost.load_hook = Loader.load;
    vmhost.load_ctx = &loader;
    return m.run(main_proto);
}

/// The stub for `platform` in a release, where each platform has a directory
/// with clozy and clozy-rt. The directory of this program is one of them, so
/// the others are next to it. The path of this program has no symbolic links,
/// so a link to clozy on PATH finds the release too. When there is no stub,
/// tell which platforms the release has and fail with NoStub.
fn platformStub(gpa: std.mem.Allocator, a: std.mem.Allocator, argv0: []const u8, platform: []const u8, with_compiler: bool) ![]const u8 {
    const self = try sys.executablePath(a, argv0);
    const root = std.fs.path.dirname(std.fs.path.dirname(self) orelse "/") orelse "/";
    const name = if (with_compiler) "clozy" else "clozy-rt";
    const plain = platform.len > 0 and std.mem.indexOfScalar(u8, platform, '/') == null and
        !std.mem.eql(u8, platform, ".") and !std.mem.eql(u8, platform, "..");
    if (plain) {
        const path = try std.fs.path.join(a, &.{ root, platform, name });
        if (sys.access(a, path, .read)) |_| return path else |_| {}
    }

    var found: std.ArrayList([]const u8) = .empty;
    // An entry that is not a directory has no stub in it.
    for (sys.listDir(a, root) catch &.{}) |entry| {
        const path = try std.fs.path.join(a, &.{ root, entry, name });
        if (sys.access(a, path, .read)) |_| try found.append(a, entry) else |_| {}
    }
    std.mem.sort([]const u8, found.items, {}, struct {
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lessThan);
    if (found.items.len == 0) {
        _ = vmrun.failFmt(gpa, "no {s} for platform {s}: {s} has no platforms\n", .{ name, platform, root });
    } else {
        const list = try std.mem.join(a, ", ", found.items);
        _ = vmrun.failFmt(gpa, "no {s} for platform {s} in {s}. The platforms are: {s}\n", .{ name, platform, root, list });
    }
    return error.NoStub;
}

/// The path of the clozy-rt in the directory of this program.
fn siblingRuntime(a: std.mem.Allocator, argv0: []const u8) ![]const u8 {
    const self = try sys.executablePath(a, argv0);
    const dir = std.fs.path.dirname(self) orelse ".";
    return std.fs.path.join(a, &.{ dir, "clozy-rt" });
}

/// True when a boolean environment variable is set to 1. Other values are false.
fn envIsOne(value: ?[]const u8) bool {
    return std.mem.eql(u8, value orelse return false, "1");
}

test {
    _ = reader;
    _ = @import("hostvalue.zig");
    _ = @import("os.zig");
    _ = payload;
    _ = @import("sys.zig");
    _ = @import("rt/utf8.zig");
    _ = @import("rt/number.zig");
    _ = @import("rt/char.zig");
    _ = @import("formcodec.zig");
    _ = @import("lz4.zig");
    _ = @import("ct.zig");
    _ = @import("expand.zig");
    _ = @import("lang.zig");
    _ = @import("vm.zig");
    _ = @import("bytecode.zig");
    _ = @import("vmgen.zig");
    _ = @import("vmhost.zig");
    _ = @import("vmrun.zig");
    _ = @import("vm_test.zig");
    _ = @import("repl.zig");
}

/// Run `src` with `load-file` and give what it printed.
fn runLoading(src: []const u8) ![]u8 {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cwd = try sys.getcwd(a);
    try vmhost.reserve();
    var message: []const u8 = "";
    const expanded = try lang.expandSource(gpa, a, src, .{ .main_path = try std.fs.path.resolve(a, &.{ cwd, "main.clj" }) }, &message);
    var out: std.ArrayList(u8) = .empty;
    vmhost.capture = &out;
    defer vmhost.capture = null;
    const m = try vmrun.Machine.create(gpa);
    defer m.destroy();
    _ = try runProgramIn(m, gpa, cwd, .{ .forms = expanded.forms, .own = expanded.own, .namespaces = expanded.namespaces });
    defer out.deinit(vmhost.allocator);
    return gpa.dupe(u8, out.items);
}

fn runProgramIn(m: *vmrun.Machine, gpa: std.mem.Allocator, cwd: []const u8, program: vmrun.Program) !u8 {
    const main_proto = m.compile(program) orelse return error.CompileFailed;
    var loader: Loader = .{ .gpa = gpa, .cwd = cwd, .roots = &.{}, .machine = m, .namespaces = program.namespaces };
    vmhost.load_hook = Loader.load;
    vmhost.load_ctx = &loader;
    defer vmhost.load_hook = null;
    return m.run(main_proto);
}

test "load-file gives the functions of a file to the program that runs" {
    const out = try runLoading(
        \\(def m (load-file "tests/load/lib.clj"))
        \\(println (sort (keys m)))
        \\(println ((get m 'user/add-base) 5))
        \\(println ((get m 'user/shout) "from the program"))
        \\(println (reduce + ((get m 'user/squares) 5)))
        \\(println ((get (load-file "tests/load/lib.clj") 'user/add-base) 1))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(
        "(user/add-base user/base user/shout user/squares)\n105\nFROM THE PROGRAM\n16\n30\n101\n",
        out,
    );
}

test "load-file gives the file the forms of its environment" {
    const out = try runLoading(
        \\(def env {:forms ['(defmacro define-filter [name & body]
        \\                     `(defn ~(symbol (str "filter-" name)) ~@body))
        \\                  '(defn twice [x] (* 2 x))]})
        \\(def m (load-file "tests/load/filters.clj" env))
        \\(println (sort (keys m)))
        \\(println ((get m 'user/filter-web) {"path" "src/web"}) ((get m 'user/filter-web) {"path" "x"}))
        \\(println ((get m 'user/filter-doubled) 21))
        \\(println ((get (load-file "tests/load/lib.clj" nil) 'user/add-base) 1))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(
        "(user/filter-all user/filter-doubled user/filter-web user/helper user/wanted)\ntrue false\n42\n101\n",
        out,
    );
}

test "load-file supports an ns form in :forms" {
    const out = try runLoading(
        \\(def m1 (load-file "tests/load/lib.clj"
        \\                   {:forms ['(ns my.plugin (:require [my.util :as u]))]}))
        \\(println (sort (keys m1)) ((get m1 'my.plugin/add-base) 2))
        \\(def env {:forms ['(ns my.filters)
        \\                  '(defmacro define-filter [name & body]
        \\                     `(defn ~(symbol (str "filter-" name)) ~@body))
        \\                  '(defn twice [x] (* 2 x))]})
        \\(def m2 (load-file "tests/load/filters.clj" env))
        \\(println (sort (keys m2)) ((get m2 'my.filters/filter-doubled) 21))
        \\(mapv (fn [bad]
        \\        (println (try (load-file "tests/load/lib.clj" bad) (catch e (:error e)))))
        \\      [{:forms ['(ns clojure.core)]} {:forms ['(ns string)]}])
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(
        "(my.plugin/add-base my.plugin/base my.plugin/shout my.plugin/squares) 102\n" ++
            "(my.filters/filter-all my.filters/filter-doubled my.filters/filter-web my.filters/helper my.filters/wanted) 42\n" ++
            ":CompileFailed\n:CompileFailed\n",
        out,
    );
}

test "load-file failures are errors that the program can catch" {
    const out = try runLoading(
        \\(defn show [path]
        \\  (try (load-file path)
        \\       (catch e (println (:error e) (string/includes? (:message e) path)))))
        \\(show "tests/load/missing.clj")
        \\(show "tests/load/broken.clj")
        \\(println (try (load-file "tests/load/broken.clj") (catch e (:message e))))
        \\(println (try (load-file "tests/load/lib.clj" {:forms [(fn [] 1)]}) (catch e (:error e))))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(
        ":FileNotFound true\n" ++
            ":CompileFailed true\n" ++
            "CompileFailed: tests/load/broken.clj:3:13: NamespaceNotFound: cannot find namespace no.such.namespace (no/such/namespace.clj or no/such/namespace.cljc in a source root)\n" ++
            ":TypeMismatch\n",
        out,
    );
}

test "load-file gives only the public definitions of the namespace of the file" {
    const out = try runLoading(
        \\(def m (load-file "tests/load/app.clj"))
        \\(println (sort (keys m)))
        \\(println ((get m 'app/run)))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("(app/run)\n[:app :util]\n", out);
}

test "load-file gives a map when the file replaces assoc and hash-map" {
    const out = try runLoading(
        \\(def m (load-file "tests/load/shadow.clj"))
        \\(println (sort (keys m)))
        \\(println ((get m 'user/hello)) ((get m 'user/assoc) {} 1 2))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("(user/assoc user/hash-map user/hello)\nhi :not-a-map\n", out);
}

test "load-file takes forms with big strings" {
    // A string of 4096 bytes or more goes to the host by reference, except for `%load-module`.
    const out = try runLoading(
        \\(def big (string/join (map (fn [_] "x") (range 5000))))
        \\(def m (load-file "tests/load/lib.clj" {:forms [(list 'def 'text big)]}))
        \\(println (sort (keys m)))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("(user/add-base user/base user/shout user/squares)\n", out);
}

test "load-file keeps sets in prelude forms as sets" {
    const out = try runLoading(
        \\(def m (load-file "tests/load/lib.clj"
        \\         {:forms [(list 'println (list 'set? #{1 2}) (list '= #{1 2} #{2 1}))]}))
        \\(println (count m))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("true true\n4\n", out);
}

test "load-file exports defonce definitions" {
    const out = try runLoading(
        \\(def m (load-file "tests/load/defonce.clj"))
        \\(println (sort (keys m)) (get m 'user/value) @(get m 'user/hits))
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("(user/hits user/value) 1 1\n", out);
}
