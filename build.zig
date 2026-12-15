const std = @import("std");
const manifest = @import("build.zig.zon");

/// The version string for this build. `-Dversion` overrides it. Otherwise git
/// is the source: the nearest tag `v<semver>` names the version. At the tag
/// the version is the tag without the `v` (`0.1.0-rc1`). After it, the
/// commit distance and the short hash follow (`0.1.0-rc1.3+9c59772`; for a
/// tag without a pre-release part, `0.1.0+3.9c59772`, so that the string
/// stays valid). Without git, or without such a tag, the version in
/// `build.zig.zon` is the base, with the commit count and hash when git is
/// there.
fn resolveVersion(b: *std.Build) []const u8 {
    if (b.option([]const u8, "version", "Override the version string (default: from git tags)")) |v| {
        return v;
    }
    const base = manifest.version;

    b.root.access(b.graph.io, ".git", .{}) catch return base;
    // The result depends on the state of git, which the cache of the
    // configuration does not track. Without this, a new tag or commit does
    // not change the version, and the binaries stay as they were.
    b.graph.poisonCache();
    var root_dir = b.root.openDir(b.graph.io, ".", .{}) catch return base;
    defer root_dir.close(b.graph.io);
    const run_opts: std.Build.RunOptions = .{
        .stderr_behavior = .ignore,
        .cwd = .{ .dir = root_dir },
    };

    // `<tag>-<distance>-g<hash>`. Only tags of releases count.
    switch (b.runFallible(&.{ "git", "describe", "--tags", "--long", "--abbrev=7", "--match", "v[0-9]*" }, run_opts)) {
        .success => |out| {
            const trimmed = std.mem.trim(u8, out, " \r\n\t");
            if (std.mem.lastIndexOfScalar(u8, trimmed, '-')) |last_dash| {
                const before_hash = trimmed[0..last_dash];
                const hash = std.mem.trimStart(u8, trimmed[last_dash + 1 ..], "g");
                if (std.mem.lastIndexOfScalar(u8, before_hash, '-')) |prev_dash| {
                    const distance = before_hash[prev_dash + 1 ..];
                    const tag = std.mem.trimStart(u8, before_hash[0..prev_dash], "v");
                    if (std.SemanticVersion.parse(tag)) |semver| {
                        if (std.mem.eql(u8, distance, "0")) return tag;
                        if (semver.pre == null) return b.fmt("{s}+{s}.{s}", .{ tag, distance, hash });
                        return b.fmt("{s}.{s}+{s}", .{ tag, distance, hash });
                    } else |_| {}
                }
            }
        },
        else => {},
    }

    // No release tag: count commits from root and read short HEAD hash.
    const count_res = b.runFallible(&.{ "git", "rev-list", "--count", "HEAD" }, run_opts);
    const hash_res = b.runFallible(&.{ "git", "rev-parse", "--short=7", "HEAD" }, run_opts);
    if (count_res == .success and hash_res == .success) {
        const count = std.mem.trim(u8, count_res.success, " \r\n\t");
        const hash = std.mem.trim(u8, hash_res.success, " \r\n\t");
        if (count.len > 0 and hash.len > 0) {
            return b.fmt("{s}.{s}+{s}", .{ base, count, hash });
        }
    }

    return base;
}

/// The regular expression library, as the module `regex` (ADR 0022).
fn addRegex(b: *std.Build, module: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const dep = b.dependency("zoptia0regex", .{ .target = target, .optimize = optimize });
    module.addImport("regex", dep.module("regex"));
}

/// The C code of a program: setjmp and longjmp, which the VM uses to come
/// back from a throw in the runtime (ADR 0005).
fn addNativeJump(b: *std.Build, module: *std.Build.Module) void {
    module.link_libc = true;
    module.addCSourceFile(.{ .file = b.path("src/native_jump.c"), .flags = &.{ "-std=gnu99", "-Wno-everything" } });
}

/// The platforms of a release, with the target that Zig builds for each.
/// The Linux binaries are static (musl), so they need nothing on the system.
const platforms = [_]struct { name: []const u8, target: []const u8 }{
    .{ .name = "linux-x86_64", .target = "x86_64-linux-musl" },
    .{ .name = "linux-aarch64", .target = "aarch64-linux-musl" },
    .{ .name = "macos-arm64", .target = "aarch64-macos.11.0" },
    .{ .name = "macos-x86_64", .target = "x86_64-macos.11.0" },
    .{ .name = "openbsd-arm64", .target = "aarch64-openbsd.7.8" },
    .{ .name = "openbsd-amd64", .target = "x86_64-openbsd.7.8" },
    .{ .name = "freebsd-arm64", .target = "aarch64-freebsd.14.0" },
    .{ .name = "freebsd-amd64", .target = "x86_64-freebsd.14.0" },
};

const Programs = struct {
    clozy: *std.Build.Step.Compile,
    clozy_rt: *std.Build.Step.Compile,
};

/// The module core_snapshot: `bytes` and `code` are the contents of the
/// files, or empty.
fn snapshotModule(b: *std.Build, files: ?[2]std.Build.LazyPath) *std.Build.Module {
    const wf = b.addWriteFiles();
    const root = if (files) |f| blk: {
        _ = wf.addCopyFile(f[0], "expanded.bin");
        _ = wf.addCopyFile(f[1], "compiled.bin");
        break :blk wf.add("snapshot.zig",
            \\pub const bytes = @embedFile("expanded.bin");
            \\pub const code = @embedFile("compiled.bin");
            \\
        );
    } else wf.add("snapshot.zig",
        \\pub const bytes = "";
        \\pub const code = "";
        \\
    );
    return b.createModule(.{ .root_source_file = root });
}

/// The core library, expanded and compiled on the build machine: the
/// snapshot that clozy loads in place of doing that for each program (ADR
/// 0010). It is the same for each target.
///
/// The generator gets a fixed version string. It does not use the version,
/// and a real one changes with each commit, which makes the generator compile
/// and run again.
fn coreSnapshot(b: *std.Build) *std.Build.Module {
    const options = b.addOptions();
    options.addOption([]const u8, "version", "snapshot");
    const root = b.createModule(.{
        .root_source_file = b.path("src/core_snapshot_main.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    addNativeJump(b, root);
    addRegex(b, root, b.graph.host, .ReleaseSafe);
    root.addImport("core_snapshot", snapshotModule(b, null));
    root.addOptions("build_options", options);
    const exe = b.addExecutable(.{ .name = "core-snapshot", .root_module = root });
    const run = b.addRunArtifact(exe);
    const expanded = run.addOutputFileArg("core.expanded");
    const compiled = run.addOutputFileArg("core.compiled");
    return snapshotModule(b, .{ expanded, compiled });
}

/// Make clozy and clozy-rt for `target`.
fn addPrograms(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    snapshot: *std.Build.Module,
    options: *std.Build.Step.Options,
) Programs {
    const release = optimize != .debug;

    // clozy: the compiler and the command line program (also the stub for
    // `--with-compiler`, so release builds match clozy-rt's size/startup flags).
    const compiler_root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = release,
        .unwind_tables = if (release) .none else null,
        .single_threaded = release,
    });
    addNativeJump(b, compiler_root);
    addRegex(b, compiler_root, target, optimize);
    compiler_root.addImport("core_snapshot", snapshot);
    compiler_root.addOptions("build_options", options);

    // clozy-rt: the runtime stub that `clozy build` attaches a program to. It
    // does not import the expander.
    const runtime_root = b.createModule(.{
        .root_source_file = b.path("src/runtime_main.zig"),
        .target = target,
        .optimize = optimize,
        // The stub is copied into every program, so keep it small.
        .strip = release,
        .unwind_tables = if (release) .none else null,
        .single_threaded = release,
    });
    addNativeJump(b, runtime_root);
    addRegex(b, runtime_root, target, optimize);
    runtime_root.addOptions("build_options", options);

    // The VM needs tail calls. The self-hosted x86_64 backend of a Debug
    // build has none, so use LLVM on every target.
    return .{
        .clozy = b.addExecutable(.{ .name = "clozy", .root_module = compiler_root, .use_llvm = true }),
        .clozy_rt = b.addExecutable(.{ .name = "clozy-rt", .root_module = runtime_root, .use_llvm = true }),
    };
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const version = resolveVersion(b);
    std.debug.print("clozy version {s}\n", .{version});

    const options = b.addOptions();
    options.addOption([]const u8, "version", version);

    const print_version = b.addSystemCommand(&.{ "printf", "%s\n", version });
    b.step("version", "Print the computed version string").dependOn(&print_version.step);

    const snapshot = coreSnapshot(b);
    const programs = addPrograms(b, target, optimize, snapshot, options);
    b.installArtifact(programs.clozy);
    b.installArtifact(programs.clozy_rt);

    // Only the stub, for building programs for another system.
    const runtime_step = b.step("runtime", "Build only clozy-rt");
    runtime_step.dependOn(&b.addInstallArtifact(programs.clozy_rt, .{}).step);

    const run_cmd = b.addRunArtifact(programs.clozy);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the CLI").dependOn(&run_cmd.step);

    // The release: PREFIX/share/clozy/PLATFORM/{clozy,clozy-rt} and
    // PREFIX/install.sh, the layout that install.sh installs. It is always
    // ReleaseSmall and ignores -Dtarget. The platforms build in parallel.
    const dist_step = b.step("dist", "Build the release of all platforms, or of those of -Dplatforms, into share/clozy/ of the prefix");
    const wanted = b.option([]const []const u8, "platforms", "The platforms of the dist step (default: all)") orelse &.{};
    for (wanted) |name| {
        for (platforms) |p| {
            if (std.mem.eql(u8, p.name, name)) break;
        } else {
            var names: []const u8 = "";
            for (platforms) |p| names = b.fmt("{s} {s}", .{ names, p.name });
            std.process.fatal("unknown platform {s}. The platforms are:{s}", .{ name, names });
        }
    }
    for (platforms) |p| {
        if (wanted.len > 0) {
            for (wanted) |name| {
                if (std.mem.eql(u8, p.name, name)) break;
            } else continue;
        }
        const query = std.Target.Query.parse(.{ .arch_os_abi = p.target }) catch |err|
            std.process.fatal("bad target {s}: {t}", .{ p.target, err });
        const release = addPrograms(b, b.resolveTargetQuery(query), .ReleaseSmall, snapshot, options);
        const dir: std.Build.InstallDir = .{ .custom = b.fmt("share/clozy/{s}", .{p.name}) };
        for ([_]*std.Build.Step.Compile{ release.clozy, release.clozy_rt }) |exe| {
            const install = b.addInstallArtifact(exe, .{
                .dest_dir = .{ .override = dir },
                .pdb_dir = .disabled,
                .h_dir = .disabled,
                .implib_dir = .disabled,
            });
            dist_step.dependOn(&install.step);
        }
    }
    dist_step.dependOn(&b.addInstallFileWithDir(b.path("install.sh"), .prefix, "install.sh").step);
    dist_step.dependOn(&b.addInstallFileWithDir(b.path("THIRD-PARTY-NOTICES.md"), .prefix, "THIRD-PARTY-NOTICES.md").step);
    dist_step.dependOn(&b.addInstallFileWithDir(b.path("LICENSE"), .prefix, "LICENSE").step);

    // Same as the executables: LLVM, for the tail calls.
    const tests = b.addTest(.{ .root_module = programs.clozy.root_module, .use_llvm = true });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(tests).step);
}
