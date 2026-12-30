//! The front end of a program: read, expand (macros, namespaces), and drop the
//! definitions that nothing uses. The result is the core language (ADR 0007),
//! which vmgen.zig compiles.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const reader = @import("reader.zig");
pub const formcodec = @import("formcodec.zig");
const expand = @import("expand.zig");
const ct = @import("ct.zig");
const Form = reader.Form;

pub const Error = expand.Error || reader.ReadError;

pub const Options = struct {
    main_path: []const u8 = "",
    source_roots: []const []const u8 = &.{},
    /// Messages show the paths of files below this directory relative to it.
    cwd: []const u8 = "",
};

/// A program in the core language.
pub const Expanded = struct {
    /// The forms, with the core library in front and the unused definitions
    /// dropped: what the backend gets.
    forms: []const reader.Form,
    /// The names that the program defines in its own code, not in a library.
    own: []const []const u8,
    /// The libraries that the program ran. A loaded file shares them.
    namespaces: []const []const u8 = &.{},
    /// For each form, where its top-level form is in the source (formatted
    /// lazily only if code generation fails), or null.
    positions: []const ?reader.Location,
    /// Where each list of the source is, for the places of a stack trace.
    spans: ?*const std.AutoHashMapUnmanaged(usize, reader.Location) = null,
};

pub fn expandSource(gpa: Allocator, arena: Allocator, src: []const u8, options: Options, message: *[]const u8) Error!Expanded {
    var runner = ct.Runner.init(gpa, &.{});
    defer runner.deinit();
    const e = try expand.Expander.init(arena, &runner);
    e.cwd = options.cwd;
    const forms = expandProgram(e, src, options) catch |err| {
        message.* = e.describe(err);
        return err;
    };
    var own: std.ArrayList([]const u8) = .empty;
    for (e.out.items, e.out_ns.items) |f, ns| {
        if (ns == null) if (definedName(f)) |n| try own.append(arena, n);
    }
    var namespaces: std.ArrayList([]const u8) = .empty;
    try namespaces.append(arena, "clojure.core");
    try namespaces.appendSlice(arena, e.loaded.items);
    const pruned = try pruneWithCore(arena, e.core_entries, e.core_src, forms, e.out_at.items, false);
    return .{ .forms = pruned.forms, .own = own.items, .namespaces = namespaces.items, .positions = pruned.positions, .spans = &e.spans };
}

fn expandProgram(e: *expand.Expander, src: []const u8, options: Options) Error![]const reader.Form {
    try e.core(@embedFile("core.clj"));
    _ = try e.program(src, options.main_path, options.source_roots);
    return e.out.items;
}

/// The forms of a file that a running program loads (load-file), in the core
/// language and with the unused definitions dropped: the core library,
/// `prelude`, the file, and last the map of its public definitions. Running
/// them gives that map: from the symbol of each public definition of the file
/// (with its namespace) to its value.
///
/// The forms of the libraries in `shared`, which the program ran, are left
/// out, except their definitions: the program may have dropped one that the
/// file needs. The tool decides which definitions to take from the program.
pub fn expandLoaded(gpa: Allocator, arena: Allocator, src: []const u8, prelude: []const reader.Form, shared: []const []const u8, options: Options, message: *[]const u8) Error!Expanded {
    var runner = ct.Runner.init(gpa, &.{});
    defer runner.deinit();
    const e = try expand.Expander.init(arena, &runner);
    e.cwd = options.cwd;
    _ = expandFile(e, src, prelude, options) catch |err| {
        message.* = e.describe(err);
        return err;
    };
    const core_shared = for (shared) |x| {
        if (std.mem.eql(u8, x, "clojure.core")) break true;
    } else false;
    var kept: std.ArrayList(reader.Form) = .empty;
    var kept_at: std.ArrayList(?expand.Location) = .empty;
    for (e.out.items, 0..) |f, i| {
        const ns = if (i < e.out_ns.items.len) e.out_ns.items[i] else null;
        if (ns) |library| {
            const is_shared = for (shared) |x| {
                if (std.mem.eql(u8, x, library)) break true;
            } else false;
            if (is_shared and definedName(f) == null) continue;
        }
        try kept.append(arena, f);
        try kept_at.append(arena, if (i < e.out_at.items.len) e.out_at.items[i] else null);
    }
    const pruned = try pruneWithCore(arena, e.core_entries, e.core_src, kept.items, kept_at.items, core_shared);
    return .{ .forms = pruned.forms, .own = &.{}, .positions = pruned.positions, .spans = &e.spans };
}

fn expandFile(e: *expand.Expander, src: []const u8, prelude: []const reader.Form, options: Options) Error![]const reader.Form {
    try e.core(@embedFile("core.clj"));
    try e.prelude(prelude, options.main_path, options.source_roots);
    const start_ns = e.currentNamespace();
    const program_start = e.out.items.len;
    const forms = try e.program(src, options.main_path, options.source_roots);
    try e.out.append(e.arena, try definitionsMap(e.arena, start_ns, forms, e.out.items[program_start..]));
    try e.out_ns.append(e.arena, null);
    try e.out_at.append(e.arena, null);
    return e.out.items;
}

/// The name that a top-level form defines, if it is def or defn.
pub const definedName = expand.definedName;

/// How many keys and values go into one `assoc`. A call with hundreds of
/// arguments is too big for one frame of the code.
const map_chunk = 16;

fn isNsForm(f: reader.Form) bool {
    return f == .list and f.list.len > 1 and f.list[0] == .symbol and std.mem.eql(u8, f.list[0].symbol, "ns") and f.list[1] == .symbol;
}

/// `(%assoc (%assoc (%hash-map) 'a a ...) 'b b ...)` for the public definitions in `expanded`
/// that are in the namespaces of the file. `expanded` also has the definitions of the
/// namespaces that the file requires, and they are not in the map.
/// The expander does not keep which definitions are private, so `source` says it:
/// a top-level `def-` or `defn-` makes its name private in the namespace where it is.
fn definitionsMap(arena: Allocator, start_ns: []const u8, source: []const reader.Form, expanded: []const reader.Form) Allocator.Error!reader.Form {
    // The names that the file defines in each of its namespaces start with these
    // prefixes. Every namespace (including `user`) has a `ns/` prefix.
    var prefixes: std.StringHashMapUnmanaged(void) = .empty;
    var private: std.StringHashMapUnmanaged(void) = .empty;
    var prefix = try std.fmt.allocPrint(arena, "{s}/", .{start_ns});
    if (source.len == 0 or !isNsForm(source[0])) try prefixes.put(arena, prefix, {});
    for (source) |f| {
        if (f != .list or f.list.len < 2 or f.list[0] != .symbol or f.list[1] != .symbol) continue;
        const head = f.list[0].symbol;
        const name = f.list[1].symbol;
        if (std.mem.eql(u8, head, "ns")) {
            prefix = try std.fmt.allocPrint(arena, "{s}/", .{name});
            try prefixes.put(arena, prefix, {});
        } else if (std.mem.eql(u8, head, "def-") or std.mem.eql(u8, head, "defn-")) {
            try private.put(arena, try std.mem.concat(arena, u8, &.{ prefix, name }), {});
        }
    }
    var names: std.ArrayList([]const u8) = .empty;
    for (expanded) |f| {
        if (f != .list or f.list.len < 2 or f.list[0] != .symbol or f.list[1] != .symbol) continue;
        const head = f.list[0].symbol;
        if (!std.mem.eql(u8, head, "def") and !std.mem.eql(u8, head, "defn") and !std.mem.eql(u8, head, "%defonce")) continue;
        const name = f.list[1].symbol;
        const ns_end = if (std.mem.indexOfScalar(u8, name, '/')) |slash| (if (slash > 0) slash + 1 else 0) else 0;
        if (name.len <= ns_end or name[ns_end] == '%') continue;
        if (!prefixes.contains(name[0..ns_end])) continue;
        if (private.contains(name)) continue;
        const seen = for (names.items) |n| {
            if (std.mem.eql(u8, n, name)) break true;
        } else false;
        if (!seen) try names.append(arena, name);
    }
    // The form is not expanded, so its names are the globals of the module. A file
    // without `ns` shares them with the core library and can replace `assoc`.
    var result: Form = .{ .list = try arena.dupe(Form, &.{.{ .symbol = "clojure.core/%hash-map" }}) };
    var at: usize = 0;
    while (at < names.items.len) {
        const end = @min(at + map_chunk, names.items.len);
        const call = try arena.alloc(Form, 2 + 2 * (end - at));
        call[0] = .{ .symbol = "clojure.core/%assoc" };
        call[1] = result;
        for (names.items[at..end], 0..) |name, i| {
            call[2 + 2 * i] = .{ .list = try arena.dupe(Form, &.{ .{ .symbol = "quote" }, .{ .symbol = name } }) };
            call[3 + 2 * i] = .{ .symbol = name };
        }
        result = .{ .list = call };
        at = end;
    }
    return result;
}

// Dropping the definitions that nothing uses.

fn collectSymbols(form: Form, found: *std.ArrayList([]const u8), arena: Allocator) Allocator.Error!void {
    switch (form) {
        .symbol => |s| try found.append(arena, s),
        .list, .vector, .map, .set => |items| for (items) |x| try collectSymbols(x, found, arena),
        else => {},
    }
}

/// Inline-first index list so single-definition names need no extra allocation.
const DefList = struct {
    first: usize,
    rest: std.ArrayList(usize) = .empty,
};

fn addDef(arena: Allocator, defs: *std.StringHashMapUnmanaged(DefList), name: []const u8, idx: usize) Allocator.Error!void {
    const entry = try defs.getOrPut(arena, name);
    if (!entry.found_existing) {
        entry.value_ptr.* = .{ .first = idx };
    } else {
        try entry.value_ptr.rest.append(arena, idx);
    }
}

const Pruned = struct {
    forms: []const Form,
    positions: []const ?reader.Location,
};

/// Drop the definitions that nothing uses, lazily decoding `core_entries`
/// (zero-copy from `core_snapshot`) only when a definition is actually reachable.
fn pruneWithCore(
    arena: Allocator,
    core_entries: []const expand.CoreEntry,
    core_src: []const u8,
    forms: []const Form,
    form_at: []const ?reader.Location,
    skip_core_non_defs: bool,
) Allocator.Error!Pruned {
    const n_core = core_entries.len;
    const total = n_core + forms.len;
    var defs: std.StringHashMapUnmanaged(DefList) = .empty;
    try defs.ensureUnusedCapacity(arena, @intCast(total));
    const live = try arena.alloc(bool, total);
    @memset(live, false);
    const decoded_core = try arena.alloc(?Form, n_core);
    @memset(decoded_core, null);
    var work: std.ArrayList(usize) = .empty;

    for (core_entries, 0..) |ce, i| {
        if (skip_core_non_defs and !ce.is_def) continue;
        if (ce.removable.len > 0) {
            try addDef(arena, &defs, ce.removable, i);
        } else {
            live[i] = true;
            try work.append(arena, i);
        }
    }
    for (forms, 0..) |form, k| {
        const i = n_core + k;
        if (expand.removableName(form)) |name| {
            try addDef(arena, &defs, name, i);
        } else {
            live[i] = true;
            try work.append(arena, i);
        }
    }

    var found: std.ArrayList([]const u8) = .empty;
    // The VM finds the %inst- functions by name when a builtin gets a deftype
    // instance (ADR 0023). No form names them, so they stay when a live form
    // makes instances.
    var inst_kept = false;
    while (work.pop()) |i| {
        const form = if (i < n_core) blk: {
            if (decoded_core[i]) |f| break :blk f;
            const f = try expand.decodeCoreEntry(arena, core_entries[i]);
            decoded_core[i] = f;
            break :blk f;
        } else forms[i - n_core];
        found.clearRetainingCapacity();
        try collectSymbols(form, &found, arena);
        for (found.items) |name| {
            if (!inst_kept and std.mem.eql(u8, name, "clojure.core/%new-instance")) {
                inst_kept = true;
                var it = defs.iterator();
                while (it.next()) |entry| {
                    if (!std.mem.startsWith(u8, entry.key_ptr.*, "clojure.core/%inst-")) continue;
                    const d = entry.value_ptr.*;
                    if (!live[d.first]) {
                        live[d.first] = true;
                        try work.append(arena, d.first);
                    }
                    for (d.rest.items) |j| {
                        if (live[j]) continue;
                        live[j] = true;
                        try work.append(arena, j);
                    }
                }
            }
            const list = defs.get(name) orelse continue;
            if (!live[list.first]) {
                live[list.first] = true;
                try work.append(arena, list.first);
            }
            for (list.rest.items) |j| {
                if (live[j]) continue;
                live[j] = true;
                try work.append(arena, j);
            }
        }
    }

    var live_count: usize = 0;
    for (live) |b| if (b) {
        live_count += 1;
    };
    const out_forms = try arena.alloc(Form, live_count);
    const out_pos = try arena.alloc(?reader.Location, live_count);
    var at_out: usize = 0;
    for (core_entries, 0..) |ce, i| {
        if (!live[i]) continue;
        out_forms[at_out] = decoded_core[i] orelse try expand.decodeCoreEntry(arena, ce);
        out_pos[at_out] = if (ce.pos == 0) null else .{ .file = "core.clj", .src = core_src, .pos = ce.pos - 1 };
        at_out += 1;
    }
    for (forms, 0..) |form, k| {
        if (!live[n_core + k]) continue;
        out_forms[at_out] = form;
        out_pos[at_out] = if (k < form_at.len) form_at[k] else null;
        at_out += 1;
    }
    return .{ .forms = out_forms, .positions = out_pos };
}

/// Drop the definitions that nothing uses. The library is a long list of
/// functions, and a program uses a few of them. A form that is not a plain
/// definition always stays, and so does what it names.
pub fn pruneUnused(arena: Allocator, forms: []const Form) Allocator.Error![]const Form {
    return (try pruneWithCore(arena, &.{}, "", forms, &.{}, false)).forms;
}

test "lazy core snapshot pruning matches eager pruning" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const gpa = std.testing.allocator;
    const prog = "(when true (println (map inc [1 2 3])))";

    // Path 1: expandSource (uses lazy zero-copy core_snapshot).
    var msg: []const u8 = "";
    const lazy = try expandSource(gpa, arena, prog, .{ .main_path = "test.clj" }, &msg);

    // Path 2: decode all core entries eagerly and prune them all upfront.
    var runner = ct.Runner.init(gpa, &.{});
    defer runner.deinit();
    const e = try expand.Expander.init(arena, &runner);
    try e.core(@embedFile("core.clj"));
    _ = try e.program(prog, "test.clj", &.{});
    var all: std.ArrayList(Form) = .empty;
    for (e.core_entries) |ce| try all.append(arena, try expand.decodeCoreEntry(arena, ce));
    try all.appendSlice(arena, e.out.items);
    const eager = try pruneUnused(arena, all.items);

    try std.testing.expect(lazy.forms.len < e.core_entries.len);
    try std.testing.expectEqual(eager.len, lazy.forms.len);
    for (eager, lazy.forms) |a, b| {
        var x: std.ArrayList(u8) = .empty;
        defer x.deinit(gpa);
        var y: std.ArrayList(u8) = .empty;
        defer y.deinit(gpa);
        try formcodec.encode(gpa, &x, a);
        try formcodec.encode(gpa, &y, b);
        try std.testing.expectEqualSlices(u8, x.items, y.items);
    }
}
