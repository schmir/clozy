//! The front end. It takes the forms of a program and gives forms in the core
//! language, which vmgen.zig compiles for the VM:
//!   literals, names, if, do, let and loop (with plain names), recur, fn (with
//!   plain parameters), def, defn, try, quote, and calls.
//! It does what is left: namespaces (`ns`, `require`, names with a slash),
//! destructuring, syntax-quote, and macros. A macro is a function that runs in
//! the VM (see ct.zig).
const std = @import("std");
const Allocator = std.mem.Allocator;
const reader = @import("reader.zig");
const Form = reader.Form;
const ct = @import("ct.zig");
const sys = @import("sys.zig");
const codec = @import("formcodec.zig");
/// The core library, expanded when clozy was built (core_snapshot_main.zig),
/// and compiled for the machine of the macros. Empty in that program itself,
/// which expands it from the source.
const core_snapshot: []const u8 = @import("core_snapshot").bytes;
pub const core_code: []const u8 = @import("core_snapshot").code;
const native_names = @import("rt/names.zig").core;
const host_ops = @import("rt/hostops.zig").list;
const prelude_names = @import("vmgen.zig").prelude_names;

pub const Error = error{
    BadForm,
    BadNs,
    Unsupported,
    PrivateName,
    UsedBeforeDefinition,
    NamespaceNotFound,
    NamespaceMismatch,
    ImportCycle,
    ExpansionTooDeep,
    MacroFailed,
    OutOfMemory,
} || ct.Error || reader.ReadError;

const max_expansion_depth = 1000;
const auto_suffix = "__auto";
const core_prefix = "clojure.core/";

const Namespace = struct {
    name: []const u8,
    /// Built-in namespaces (`clojure.core` and `string`). Every name is public.
    builtin: bool = false,
    /// Its top-level names. The value is true for a private one.
    defs: std.StringHashMapUnmanaged(bool) = .empty,
    aliases: std.StringHashMapUnmanaged([]const u8) = .empty,
    refers: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The unprefixed names that the namespace used, and how often. A definition of one is an error.
    unprefixed_uses: std.StringHashMapUnmanaged(u32) = .empty,
    state: enum { declared, loading, loaded } = .declared,
    /// How many reify sites hoisted a type cache. The count is per namespace,
    /// so a site gets the same name in each module that expands the namespace.
    reify_sites: usize = 0,
};

/// Namespaces that the compiler has in itself.
const embedded_namespaces = [_]struct { name: []const u8, source: []const u8 }{
    .{ .name = "babashka.fs", .source = @embedFile("fs.clj") },
    .{ .name = "clozy.io", .source = @embedFile("io.clj") },
    .{ .name = "clozy.process", .source = @embedFile("process.clj") },
    .{ .name = "clozy.signal", .source = @embedFile("signal.clj") },
    .{ .name = "clojure.set", .source = @embedFile("set.clj") },
    .{ .name = "clojure.math", .source = @embedFile("math.clj") },
    .{ .name = "clojure.edn", .source = @embedFile("edn.clj") },
    .{ .name = "babashka.cli", .source = @embedFile("cli.clj") },
    .{ .name = "clojure.data.json", .source = @embedFile("json.clj") },
    .{ .name = "clojure.test", .source = @embedFile("test.clj") },
};

/// A place in a source file.
pub const Location = reader.Location;

/// One top-level form of the core library kept as encoded bytes until
/// `lang.zig` determines that the program actually uses it.
pub const CoreEntry = struct {
    /// Position in `core.clj` (`0` = none, else `pos - 1`).
    pos: u32,
    /// True when the form is a top-level definition (`def`, `def-`, `defn`, `defn-`, `%defonce`).
    is_def: bool,
    /// Non-empty when `pruneUnused` can drop this form unless referenced by name.
    removable: []const u8,
    /// Encoded `Form` bytes in the snapshot (decoded lazily with `decodeCoreEntry`).
    bytes: []const u8,
};

/// The name that a top-level form defines, if it is def, defn, or %defonce.
pub fn definedName(f: Form) ?[]const u8 {
    if (f != .list or f.list.len < 2 or f.list[0] != .symbol or f.list[1] != .symbol) return null;
    const head = f.list[0].symbol;
    for ([_][]const u8{ "def", "def-", "defn", "defn-", "%defonce" }) |d| {
        if (std.mem.eql(u8, head, d)) return f.list[1].symbol;
    }
    return null;
}

/// The name of a top-level definition that can be dropped when nothing references it.
pub fn removableName(form: Form) ?[]const u8 {
    if (form != .list or form.list.len < 3 or form.list[0] != .symbol or form.list[1] != .symbol) return null;
    const head = form.list[0].symbol;
    if (std.mem.eql(u8, head, "defn") or std.mem.eql(u8, head, "defn-")) return form.list[1].symbol;
    if ((std.mem.eql(u8, head, "def") or std.mem.eql(u8, head, "def-")) and form.list.len == 3) {
        return switch (form.list[2]) {
            .nil, .bool, .int, .float, .string, .keyword => form.list[1].symbol,
            .list => |items| if (items.len > 0 and items[0] == .symbol and
                (std.mem.eql(u8, items[0].symbol, "fn") or newAtom(items) or builtinTypeCall(items)))
                form.list[1].symbol
            else
                null,
            else => null,
        };
    }
    return null;
}

/// `(atom x)` with plain data: making it has no effect, so an unused one can go.
fn newAtom(items: []const Form) bool {
    if (items.len != 2 or items[0] != .symbol or !std.mem.eql(u8, items[0].symbol, core_prefix ++ "atom")) return false;
    return switch (items[1]) {
        .nil, .bool, .int, .float, .string, .keyword => true,
        .vector, .map, .set => |inner| inner.len == 0,
        else => false,
    };
}

fn builtinTypeCall(items: []const Form) bool {
    return items.len == 2 and items[0] == .symbol and
        std.mem.eql(u8, items[0].symbol, core_prefix ++ "%builtin-type") and
        items[1] == .keyword;
}

/// Decode one lazily-loaded core form, borrowing text slices directly from the snapshot bytes.
pub fn decodeCoreEntry(arena: Allocator, entry: CoreEntry) Allocator.Error!Form {
    var r: codec.Reader = .{ .bytes = entry.bytes };
    const f = codec.decodeBorrowed(arena, &r) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => @panic("the snapshot of the core library is damaged"),
    };
    if (r.at != entry.bytes.len) @panic("the snapshot of the core library is damaged");
    return f;
}

/// A name that a form binds. `renamed` is the name that the output uses for it.
const Local = struct { name: []const u8, renamed: []const u8 };

const FieldSpec = struct { name: []const u8, mutable: bool };

const DeftypeScope = struct {
    self_sym: []const u8,
    fields: []const FieldSpec,
    outer_locals: []const Local,
    /// Non-null during cached `reify`: set when an uncaptured outer local is referenced
    /// (for example via an unhygienic macro), so `reifyForm` falls back to non-cached expansion.
    escaped_local: ?*bool = null,
    /// Enclosing `deftype` or cached `reify` scope, so nested forms check all outer locals.
    parent: ?*const DeftypeScope = null,
};

/// The core forms that the expander writes into its output. Core globals and
/// builtins carry the `clojure.core/` prefix, so only these special forms and
/// syntax-quoted prefixed binders need renaming when shadowed by a local.
const written_names = [_][]const u8{
    "let", "loop", "fn", "quote", "do", "if", "def", "def-", "defn", "try", "recur",
};

pub const Expander = struct {
    arena: Allocator,
    runner: *ct.Runner,
    /// The expanded forms, in order.
    out: std.ArrayList(Form) = .empty,
    roots: []const []const u8 = &.{},
    /// A line that says what went wrong, for the user.
    message: []const u8 = "",
    /// Where it went wrong. The innermost source form that failed sets it.
    where: ?Location = null,
    /// The prefix that `describe` removes from a file name.
    cwd: []const u8 = "",
    /// The source of each list, vector and map that a file has, by the address of its items.
    spans: std.AutoHashMapUnmanaged(usize, Location) = .empty,
    /// The top-level form that expands now.
    at: ?Location = null,
    /// The source of each form in `out`.
    out_at: std.ArrayList(?Location) = .empty,
    /// The namespace of the library that made each form in `out`:
    /// "clojure.core" for the core library, null for the program and the prelude.
    out_ns: std.ArrayList(?[]const u8) = .empty,
    /// The library that expands now, for `out_ns`.
    library: ?[]const u8 = null,
    /// The namespaces that `require` loaded, in the order that they finished.
    loaded: std.ArrayList([]const u8) = .empty,

    locals: std.ArrayList(Local) = .empty,
    namespaces: std.StringHashMapUnmanaged(*Namespace) = .empty,
    user_ns: Namespace = .{ .name = "user", .state = .loaded },
    /// The core library. It is the only namespace whose names are not prefixed.
    core_ns: Namespace = .{ .name = "clojure.core", .builtin = true, .state = .loaded },
    current: *Namespace = undefined,
    macros: std.StringHashMapUnmanaged(void) = .empty,
    /// The full names of the definitions that are expanded so far. `resolve` finds them.
    globals: std.StringHashMapUnmanaged(void) = .empty,
    /// The uses that `unprefixed_uses` counts, in order, so a rollback can undo them.
    use_log: std.ArrayList(struct { ns: *Namespace, name: []const u8 }) = .empty,
    /// The record types by full name, with the number of their own fields (ADR 0024).
    records: std.StringHashMapUnmanaged(usize) = .empty,
    gensym_counter: usize = 0,
    expansion_depth: usize = 0,
    /// After the core library is in, macros see only its functions.
    core_done: bool = false,
    /// How many forms of `out` the runner has seen.
    macro_synced: usize = 0,
    /// Lazily-decoded core forms from `core_snapshot` (empty when expanded from source).
    core_entries: []const CoreEntry = &.{},
    /// Source text of `core.clj`, for error locations of lazily-decoded core forms.
    core_src: []const u8 = "",
    /// Active deftype or cached reify scope while expanding a method body.
    deftype_scope: ?*const DeftypeScope = null,
    /// True while expanding the body of a `defmacro` (cannot hoist top-level defs to `out`).
    in_defmacro: bool = false,

    pub fn init(arena: Allocator, runner: *ct.Runner) Allocator.Error!*Expander {
        const e = try arena.create(Expander);
        e.* = .{ .arena = arena, .runner = runner };
        e.current = &e.user_ns;
        runner.compiler = askFor;
        runner.compiler_ctx = e;
        try e.namespaces.put(arena, "user", &e.user_ns);
        const builtin_string = try arena.create(Namespace);
        builtin_string.* = .{ .name = "string", .builtin = true, .state = .loaded };
        try e.namespaces.put(arena, "string", builtin_string);
        // The core functions have no prefix, so clojure.core/inc is inc.
        try e.namespaces.put(arena, "clojure.core", &e.core_ns);
        return e;
    }

    fn diag(e: *Expander, comptime fmt: []const u8, args: anytype) void {
        e.message = std.fmt.allocPrint(e.arena, fmt, args) catch "out of memory";
    }

    /// One line for the user: the file, the line and the column, the error, and the message.
    pub fn describe(e: *Expander, err: anyerror) []const u8 {
        const sep: []const u8 = if (e.message.len > 0) ": " else "";
        const w = e.where orelse
            return std.fmt.allocPrint(e.arena, "{t}{s}{s}", .{ err, sep, e.message }) catch "out of memory";
        const lc = reader.lineCol(w.src, w.pos);
        return std.fmt.allocPrint(e.arena, "{s}:{d}:{d}: {t}{s}{s}", .{ w.displayFile(e.cwd), lc.line, lc.col, err, sep, e.message }) catch "out of memory";
    }

    /// Read the forms of a file and keep where they are. On an error, set `where`.
    pub fn read(e: *Expander, file: []const u8, src: []const u8) Error!reader.Top {
        var spans: std.ArrayList(reader.Span) = .empty;
        var err_pos: usize = 0;
        const forms = reader.readTop(e.arena, src, &err_pos, &spans) catch |err| {
            if (e.where == null) {
                e.where = .{ .file = file, .src = src, .pos = err_pos };
                if (err == error.Unsupported) {
                    const n: usize = if (src[err_pos] == '#' and err_pos + 1 < src.len) 2 else 1;
                    e.diag("the reader does not support {s}", .{src[err_pos..][0..n]});
                }
            }
            return err;
        };
        try e.spans.ensureUnusedCapacity(e.arena, @intCast(spans.items.len));
        for (spans.items) |span| e.spans.putAssumeCapacity(span.items, .{ .file = file, .src = src, .pos = span.pos });
        return forms;
    }

    /// The source with a first line that starts with #! made into spaces, so
    /// that a script can name its interpreter. The offsets do not change.
    fn skipShebang(arena: Allocator, src: []const u8) Allocator.Error![]const u8 {
        if (!std.mem.startsWith(u8, src, "#!")) return src;
        const copy = try arena.dupe(u8, src);
        const end = std.mem.indexOfScalar(u8, copy, '\n') orelse copy.len;
        @memset(copy[0..end], ' ');
        return copy;
    }

    /// Set `where` to the source of `items`, if it has one and `where` is not set.
    fn locate(e: *Expander, items: []const Form) void {
        if (e.where != null or items.len == 0) return;
        e.where = e.spans.get(@intFromPtr(items.ptr));
    }

    /// Expand top-level forms. `starts` has the offset of each form in `src`.
    fn topAll(e: *Expander, file: []const u8, src: []const u8, forms: []const Form, starts: ?[]const usize) Error!void {
        const saved = e.at;
        defer e.at = saved;
        // The namespace of an ns form is ready for a later ns form, or a later require, to use it.
        var last_ns: ?*Namespace = null;
        for (forms, 0..) |f, i| {
            e.at = if (starts) |s| .{ .file = file, .src = src, .pos = s[i] } else null;
            const resolved = e.autoKeywords(f) catch |err| {
                if (e.where == null) e.where = e.at;
                return err;
            };
            const is_ns = resolved == .list and isCall(resolved.list, "ns");
            if (is_ns) {
                if (last_ns) |prev| prev.state = .loaded;
                last_ns = null;
            }
            e.top(resolved) catch |err| {
                if (e.where == null) e.where = e.at;
                return err;
            };
            if (is_ns and e.current.state == .loading) last_ns = e.current;
        }
        if (last_ns) |prev| prev.state = .loaded;
    }

    // Helpers

    /// Code that raises :Unsupported when it runs.
    fn unsupported(e: *Expander, what: []const u8) Error!Form {
        const message = try std.fmt.allocPrint(e.arena, "Unsupported: {s}", .{what});
        const items = try e.arena.dupe(Form, &.{
            .{ .keyword = "type" },    .{ .keyword = "runtime-error" },
            .{ .keyword = "error" },   .{ .keyword = "Unsupported" },
            .{ .keyword = "message" }, .{ .string = message },
        });
        // The map is constant and is not expanded again, so a local called throw cannot hide the call.
        return e.call(core_prefix ++ "throw", &.{.{ .map = items }});
    }

    /// The form with each ::kw as :ns/kw, where ns is the current namespace,
    /// and each ::alias/kw as :ns/kw, where ns is the namespace of the alias.
    /// The reader cannot do it, because it does not know the namespace. The
    /// reader reads ::kw as the keyword :kw with a : in front of its name.
    /// A form that has no such keyword stays the same object, so that the
    /// source of its lists is still known.
    fn autoKeywords(e: *Expander, f: Form) Error!Form {
        switch (f) {
            .keyword => |k| {
                if (k.len < 2 or k[0] != ':') return f;
                const text = k[1..];
                if (std.mem.indexOfScalar(u8, text, '/')) |slash| {
                    const alias = text[0..slash];
                    const ns = e.namespaceFor(alias) orelse {
                        e.diag("::{s} has no namespace or alias {s}", .{ text, alias });
                        return error.BadForm;
                    };
                    return .{ .keyword = try std.fmt.allocPrint(e.arena, "{s}/{s}", .{ ns.name, text[slash + 1 ..] }) };
                }
                return .{ .keyword = try std.fmt.allocPrint(e.arena, "{s}/{s}", .{ e.current.name, text }) };
            },
            .list => |items| return .{ .list = try e.autoKeywordItems(items) },
            .vector => |items| return .{ .vector = try e.autoKeywordItems(items) },
            .map => |items| return .{ .map = try e.autoKeywordItems(items) },
            .set => |items| return .{ .set = try e.autoKeywordItems(items) },
            else => return f,
        }
    }

    fn autoKeywordItems(e: *Expander, items: []const Form) Error![]const Form {
        var out: ?[]Form = null;
        for (items, 0..) |x, i| {
            const y = try e.autoKeywords(x);
            if (out == null and !sameForm(x, y)) {
                out = try e.arena.alloc(Form, items.len);
                @memcpy(out.?[0..i], items[0..i]);
            }
            if (out) |o| o[i] = y;
        }
        const changed = out orelse return items;
        // Keep the source of the list for messages.
        if (e.spans.get(@intFromPtr(items.ptr))) |where| try e.spans.put(e.arena, @intFromPtr(changed.ptr), where);
        return changed;
    }

    /// Whether autoKeywords gave back the same form.
    fn sameForm(a: Form, b: Form) bool {
        return switch (a) {
            .keyword => |k| b == .keyword and k.ptr == b.keyword.ptr,
            .list => |items| b == .list and items.ptr == b.list.ptr,
            .vector => |items| b == .vector and items.ptr == b.vector.ptr,
            .map => |items| b == .map and items.ptr == b.map.ptr,
            .set => |items| b == .set and items.ptr == b.set.ptr,
            else => true,
        };
    }

    fn isCall(items: []const Form, name: []const u8) bool {
        return items.len > 0 and items[0] == .symbol and std.mem.eql(u8, items[0].symbol, name);
    }

    fn isKeyword(f: Form, name: []const u8) bool {
        return f == .keyword and std.mem.eql(u8, f.keyword, name);
    }

    fn eq(a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }

    fn call(e: *Expander, name: []const u8, args: []const Form) Error!Form {
        const items = try e.arena.alloc(Form, args.len + 1);
        items[0] = .{ .symbol = name };
        @memcpy(items[1..], args);
        return .{ .list = items };
    }

    fn gensymName(e: *Expander, prefix: []const u8) Error![]const u8 {
        e.gensym_counter += 1;
        return std.fmt.allocPrint(e.arena, "{s}__{d}", .{ prefix, e.gensym_counter });
    }

    fn isLocal(e: *Expander, name: []const u8) bool {
        return e.localName(name) != null;
    }

    /// The name in the output of the local `name`, when there is one.
    fn localName(e: *Expander, name: []const u8) ?[]const u8 {
        var i = e.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (eq(e.locals.items[i].name, name)) return e.locals.items[i].renamed;
        }
        return null;
    }

    /// Makes `name` a local from now on. Gives the name that the output uses for it.
    fn bindLocal(e: *Expander, name: []const u8) Error![]const u8 {
        var renamed = name;
        // Core globals and builtins carry `clojure.core/` in the output, so only
        // special forms and syntax-quoted prefixed binders need another name.
        var rename = std.mem.startsWith(u8, name, core_prefix) and name.len > core_prefix.len;
        for (written_names) |written| {
            if (eq(name, written)) rename = true;
        }
        if (rename) renamed = try e.gensymName(stripCorePrefix(name));
        try e.locals.append(e.arena, .{ .name = name, .renamed = renamed });
        return renamed;
    }

    /// True if the list is a core form that a local of the same name cannot
    /// hide, as in Clojure. The expander and the macros of the core library
    /// write these forms into their output, where they must keep their
    /// meaning. A local of such a name is still a value. let, loop and fn are
    /// the forms only when their arguments have the shape of the form, so a
    /// local called fn can still be called, as in (fn x).
    fn isCoreForm(items: []const Form) bool {
        const head = items[0].symbol;
        const names = [_][]const u8{ "if", "do", "recur", "quote", "syntax-quote", "def", "def-", "try", "new", "set!", "var" };
        for (names) |n| if (eq(head, n)) return true;
        if (eq(head, "let") or eq(head, "loop")) return items.len >= 2 and items[1] == .vector;
        if (eq(head, "fn")) {
            if (items.len < 2) return false;
            if (isFnParams(items[1])) return true;
            return items[1] == .symbol and items.len >= 3 and isFnParams(items[2]);
        }
        return false;
    }

    /// A parameter vector, or an arity (a list that starts with one).
    fn isFnParams(f: Form) bool {
        return f == .vector or (f == .list and f.list.len > 0 and f.list[0] == .vector);
    }

    fn isSpecialForm(s: []const u8) bool {
        const names = [_][]const u8{
            "if",            "do",          "def",          "def-",    "defn",             "defn-",   "fn",           "let",
            "loop",          "recur",       "quote",        "try",     "catch",            "finally", "ns",           "require",
            "defmacro",      "&",           "syntax-quote", "unquote", "unquote-splicing", "var",     "%unsupported", "%defonce",
            "%maybe-global", "defprotocol", "deftype",      "reify",   "new",              "set!",    "defrecord",
        };
        for (names) |n| if (eq(s, n)) return true;
        return false;
    }

    // Namespaces

    fn namespaceFor(e: *Expander, prefix: []const u8) ?*Namespace {
        if (e.current.aliases.get(prefix)) |name| return e.namespaces.get(name);
        return e.namespaces.get(prefix);
    }

    fn splitNamespace(s: []const u8) ?struct { ns: []const u8, name: []const u8 } {
        const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
        if (slash == 0 or slash + 1 >= s.len) return null;
        return .{ .ns = s[0..slash], .name = s[slash + 1 ..] };
    }

    fn qualified(e: *Expander, ns: *Namespace, name: []const u8) Error![]const u8 {
        return std.fmt.allocPrint(e.arena, "{s}/{s}", .{ ns.name, name });
    }

    /// Register a REPL-owned global (such as `*1`) in `clojure.core`.
    pub fn defineCoreGlobal(e: *Expander, short: []const u8, full: []const u8) Allocator.Error!void {
        try e.core_ns.defs.put(e.arena, short, false);
        try e.globals.put(e.arena, full, {});
    }

    /// The global that the symbol `s` means where it is used. Outside `clojure.core`, it notes
    /// an unprefixed name that is not a core name, so that `define` can reject a later definition.
    fn useName(e: *Expander, s: []const u8) Error![]const u8 {
        const full = try e.globalName(s);
        const cur = e.current;
        if (cur != &e.core_ns and eq(full, s) and splitNamespace(s) == null) {
            const entry = try cur.unprefixed_uses.getOrPut(e.arena, s);
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
            try e.use_log.append(e.arena, .{ .ns = cur, .name = s });
        }
        return full;
    }

    /// The global that the symbol `s` means where it is written.
    fn globalName(e: *Expander, s: []const u8) Error![]const u8 {
        if (splitNamespace(s)) |parts| {
            if (e.namespaceFor(parts.ns)) |ns| {
                if (ns != e.current) {
                    if (ns.defs.get(parts.name)) |private| {
                        if (private) {
                            e.diag("{s}/{s} is private", .{ ns.name, parts.name });
                            return error.PrivateName;
                        }
                    }
                }
                return e.qualified(ns, parts.name);
            }
            return s;
        }
        const cur = e.current;
        if (cur.defs.contains(s)) return e.qualified(cur, s);
        if (cur.refers.get(s)) |full| return full;
        if (cur == &e.core_ns and !isSpecialForm(s)) return e.qualified(cur, s);
        if (e.isCoreName(s)) return e.qualified(&e.core_ns, s);
        return s;
    }

    /// What `resolve` gives in a macro: the full name of the definition that the
    /// symbol `s` means where the macro is used, or null. Like Clojure, it finds
    /// only the definitions before the use, and not locals or special forms.
    pub fn resolveName(e: *Expander, s: []const u8) ?[]const u8 {
        const full = e.globalName(s) catch return null;
        if (e.globals.contains(full) or e.macros.contains(full)) return full;
        if (eq(full, "defprotocol") or eq(full, "deftype") or eq(full, "defrecord") or eq(full, "reify")) return full;
        if (isBuiltinOrPrelude(full)) return full;
        return null;
    }

    /// The answer to (%compiler query arg) in a macro, where the macro is used:
    ///   "resolve": the full name of the definition that arg means, or null.
    ///   "macro": "true" when arg means a macro, else null.
    ///   "ns": the name of the namespace that is compiled. clozy has no *ns*.
    pub fn ask(e: *Expander, query: []const u8, arg: []const u8) ?[]const u8 {
        if (eq(query, "resolve")) return e.resolveName(arg);
        if (eq(query, "macro")) {
            const full = e.globalName(arg) catch return null;
            if (e.macros.contains(full) or eq(full, "defprotocol") or eq(full, "deftype") or eq(full, "defrecord") or eq(full, "reify")) {
                return "true";
            }
            return null;
        }
        if (eq(query, "ns")) return e.current.name;
        return null;
    }

    fn askFor(ctx: ?*anyopaque, query: []const u8, arg: []const u8) ?[]const u8 {
        const e: *Expander = @ptrCast(@alignCast(ctx.?));
        return e.ask(query, arg);
    }

    fn qualifyForQuote(e: *Expander, s: []const u8) Error![]const u8 {
        if (isSpecialForm(s)) return s;
        if (splitNamespace(s)) |parts| {
            if (e.namespaceFor(parts.ns)) |ns| return e.qualified(ns, parts.name);
            return s;
        }
        const cur = e.current;
        if (cur.defs.contains(s)) return e.qualified(cur, s);
        if (cur.refers.get(s)) |full| return full;
        // A core global means the same where the macro is used, unless that namespace
        // has its own definition of the name. The prefix says that the core global is meant.
        // A binder gets the prefix too, so it still matches its uses. Code that takes a name
        // as text (definitions, fields, methods, :keys) drops the prefix.
        if (cur == &e.core_ns or e.isCoreName(s)) {
            return e.qualified(&e.core_ns, s);
        }
        return s;
    }

    fn isCoreName(e: *Expander, s: []const u8) bool {
        if (splitNamespace(s) != null) return false;
        if (e.core_ns.defs.contains(s)) return true;
        for (prelude_names) |n| if (eq(stripCorePrefix(n), s)) return true;
        for (native_names) |n| if (eq(n, s)) return true;
        for (host_ops) |op| if (eq(op.program, s)) return true;
        return false;
    }

    fn isBuiltinOrPrelude(full: []const u8) bool {
        for (prelude_names) |n| if (eq(n, full)) return true;
        if (std.mem.startsWith(u8, full, core_prefix) and full.len > core_prefix.len) {
            const short = full[core_prefix.len..];
            if (splitNamespace(short) != null) return false;
            for (native_names) |n| if (eq(n, short)) return true;
            for (host_ops) |op| if (eq(op.program, short)) return true;
            return false;
        }
        for (native_names) |n| if (eq(n, full)) return true;
        for (host_ops) |op| if (eq(op.program, full)) return true;
        return false;
    }

    fn getOrCreateNamespace(e: *Expander, name: []const u8) Error!*Namespace {
        if (e.namespaces.get(name)) |ns| return ns;
        if (eq(name, "clojure.string")) return e.namespaces.get("string").?;
        const ns = try e.arena.create(Namespace);
        ns.* = .{ .name = name };
        try e.namespaces.put(e.arena, name, ns);
        return ns;
    }

    fn isReservedNamespace(name: []const u8) bool {
        return eq(name, "string") or eq(name, "clojure.string") or eq(name, "clojure.core");
    }

    fn nsForm(e: *Expander, args: []const Form) Error!void {
        if (args.len == 0 or args[0] != .symbol) return error.BadNs;
        if (isReservedNamespace(args[0].symbol)) {
            e.diag("cannot use built-in namespace {s}", .{args[0].symbol});
            return error.BadNs;
        }
        const ns = try e.getOrCreateNamespace(args[0].symbol);
        const saved_current = e.current;
        const prev_state = ns.state;
        e.current = ns;
        if (ns.state == .declared) ns.state = .loading;
        errdefer {
            ns.state = prev_state;
            e.current = saved_current;
        }
        var rest = args[1..];
        if (rest.len > 0 and rest[0] == .string) rest = rest[1..];
        if (rest.len > 0 and rest[0] == .map) rest = rest[1..];
        for (rest) |clause| {
            if (clause != .list or clause.list.len == 0 or clause.list[0] != .keyword) return error.BadNs;
            errdefer e.locate(clause.list);
            const kind = clause.list[0].keyword;
            if (eq(kind, "require") or eq(kind, "use")) {
                for (clause.list[1..]) |spec| {
                    errdefer if (spec == .vector) e.locate(spec.vector);
                    try e.requireSpec(spec, eq(kind, "use"));
                }
            } else if (!eq(kind, "refer-clojure")) {
                e.diag("(:{s} ...) is not supported in ns", .{kind});
                return error.Unsupported;
            }
        }
    }

    fn requireForm(e: *Expander, args: []const Form) Error!void {
        for (args) |arg| {
            if (arg != .list or arg.list.len != 2 or !isCall(arg.list, "quote")) {
                e.diag("require takes quoted namespaces, such as (require '[a.b :as b]); a computed namespace is not possible", .{});
                return error.BadNs;
            }
            try e.requireSpec(arg.list[1], false);
        }
    }

    fn requireSpec(e: *Expander, spec: Form, refer_all: bool) Error!void {
        var name: []const u8 = undefined;
        var options: []const Form = &.{};
        switch (spec) {
            .symbol => |s| name = s,
            .vector => |v| {
                if (v.len == 0 or v[0] != .symbol) {
                    e.diag("a namespace vector of require starts with the namespace name", .{});
                    return error.BadNs;
                }
                name = v[0].symbol;
                options = v[1..];
            },
            else => {
                e.diag("a namespace of require is a symbol or a vector that starts with a symbol", .{});
                return error.BadNs;
            },
        }
        const target = try e.loadNamespace(name);
        if (options.len % 2 != 0) {
            e.diag("the options of require are keys and values: [ns :as alias] or [ns :refer [names]]", .{});
            return error.BadNs;
        }
        var i: usize = 0;
        while (i < options.len) : (i += 2) {
            const value = options[i + 1];
            if (isKeyword(options[i], "as")) {
                if (value != .symbol) {
                    e.diag(":as of require takes a symbol", .{});
                    return error.BadNs;
                }
                try e.current.aliases.put(e.arena, value.symbol, target.name);
            } else if (isKeyword(options[i], "refer")) {
                if (isKeyword(value, "all")) {
                    try e.referAll(target);
                } else if (value == .vector) {
                    for (value.vector) |n| {
                        if (n != .symbol) {
                            e.diag(":refer of require takes symbols", .{});
                            return error.BadNs;
                        }
                        try e.referName(target, n.symbol);
                    }
                } else {
                    e.diag(":refer of require takes :all or a vector of symbols", .{});
                    return error.BadNs;
                }
            } else {
                e.diag("unknown option of require; use :as or :refer", .{});
                return error.BadNs;
            }
        }
        if (refer_all) try e.referAll(target);
    }

    fn referName(e: *Expander, target: *Namespace, name: []const u8) Error!void {
        if (!target.builtin) {
            const private = target.defs.get(name) orelse {
                e.diag("{s} does not define {s}", .{ target.name, name });
                return error.BadNs;
            };
            if (private) {
                e.diag("{s}/{s} is private", .{ target.name, name });
                return error.PrivateName;
            }
        }
        try e.current.refers.put(e.arena, name, try e.qualified(target, name));
    }

    fn referAll(e: *Expander, target: *Namespace) Error!void {
        if (target.builtin) {
            // The functions are core globals that start with `string/`.
            for (native_names) |n| try e.referBuiltin(n);
            var globals = e.globals.keyIterator();
            while (globals.next()) |n| try e.referBuiltin(n.*);
            return;
        }
        var it = target.defs.iterator();
        while (it.next()) |entry| {
            if (!entry.value_ptr.*) try e.current.refers.put(e.arena, entry.key_ptr.*, try e.qualified(target, entry.key_ptr.*));
        }
    }

    fn referBuiltin(e: *Expander, full: []const u8) Error!void {
        const prefix = "string/";
        if (std.mem.startsWith(u8, full, prefix)) try e.current.refers.put(e.arena, full[prefix.len..], full);
    }

    /// The file of a namespace below a source root, with no extension:
    /// my.app-x becomes my/app_x.
    fn namespacePath(e: *Expander, name: []const u8) Error![]const u8 {
        const out = try e.arena.alloc(u8, name.len);
        for (name, 0..) |ch, i| out[i] = switch (ch) {
            '.' => '/',
            '-' => '_',
            else => ch,
        };
        return out;
    }

    /// Clojure also looks for .clj in all roots before .cljc.
    const source_extensions = [_][]const u8{ ".clj", ".cljc" };

    fn loadNamespace(e: *Expander, name: []const u8) Error!*Namespace {
        if (eq(name, "clojure.string")) return e.namespaces.get("string").?;
        if (e.namespaces.get(name)) |ns| {
            switch (ns.state) {
                .loaded => return ns,
                .loading => {
                    e.diag("namespace {s} requires itself", .{name});
                    return error.ImportCycle;
                },
                .declared => {},
            }
        }
        const stem = try e.namespacePath(name);
        const relative = try std.mem.concat(e.arena, u8, &.{ stem, ".clj" });
        var source: ?[]const u8 = null;
        var path: ?[]const u8 = null;
        for (embedded_namespaces) |embedded| {
            if (eq(embedded.name, name)) source = embedded.source;
        }
        search: for (source_extensions) |ext| {
            if (source != null) break;
            for (e.roots) |root| {
                const candidate = try std.mem.concat(e.arena, u8, &.{ try std.fs.path.join(e.arena, &.{ root, stem }), ext });
                source = sys.readFileAlloc(e.arena, candidate, 16 * 1024 * 1024) catch continue;
                path = candidate;
                break :search;
            }
        }
        const text = source orelse {
            e.diag("cannot find namespace {s} ({s}.clj or {s}.cljc in a source root)", .{ name, stem, stem });
            return error.NamespaceNotFound;
        };
        const file = path orelse relative;
        const read_forms = try e.read(file, text);
        const forms = read_forms.forms;
        if (forms.len == 0 or forms[0] != .list or !isCall(forms[0].list, "ns") or forms[0].list.len < 2 or
            forms[0].list[1] != .symbol or !eq(forms[0].list[1].symbol, name))
        {
            e.diag("{s} must start with (ns {s})", .{ file, name });
            return error.NamespaceMismatch;
        }
        const ns = try e.getOrCreateNamespace(name);
        ns.state = .loading;
        errdefer ns.state = .declared;
        const saved = e.current;
        const saved_library = e.library;
        e.current = &e.user_ns;
        e.library = name;
        errdefer {
            e.current = saved;
            e.library = saved_library;
        }
        try e.topAll(file, text, forms, read_forms.starts);
        e.current = saved;
        e.library = saved_library;
        ns.state = .loaded;
        try e.loaded.append(e.arena, name);
        return ns;
    }

    // Top level

    fn setRoots(e: *Expander, main_path: []const u8, first_form: ?Form, extra_roots: []const []const u8) Error!void {
        var roots: std.ArrayList([]const u8) = .empty;
        if (main_path.len > 0) {
            if (std.fs.path.dirname(main_path)) |dir| try roots.append(e.arena, dir);
            if (first_form) |first| {
                if (first == .list and isCall(first.list, "ns") and first.list.len > 1 and first.list[1] == .symbol) {
                    const stem = try e.namespacePath(first.list[1].symbol);
                    const ext = std.fs.path.extension(main_path);
                    const main_stem = main_path[0 .. main_path.len - ext.len];
                    if (std.mem.endsWith(u8, main_stem, stem) and main_stem.len > stem.len + 1) {
                        try roots.append(e.arena, main_stem[0 .. main_stem.len - stem.len - 1]);
                    }
                }
            }
        }
        try roots.appendSlice(e.arena, extra_roots);
        e.roots = roots.items;
    }

    /// Expand a program: the forms that the user wrote.
    /// It gives the forms that were read.
    pub fn program(e: *Expander, src: []const u8, main_path: []const u8, extra_roots: []const []const u8) Error![]const Form {
        const file = if (main_path.len > 0) main_path else "input";
        const read_forms = try e.read(file, try skipShebang(e.arena, src));
        const forms = read_forms.forms;
        try e.setRoots(main_path, if (forms.len > 0) forms[0] else null, extra_roots);
        try e.topAll(file, src, forms, read_forms.starts);
        return forms;
    }

    /// Expand forms that a program gives to a file that it loads: macros and
    /// helpers that the file can use. They start in the user namespace, and may
    /// include an `ns` form to switch the namespace and require libraries.
    pub fn prelude(e: *Expander, forms: []const Form, main_path: []const u8, extra_roots: []const []const u8) Error!void {
        try e.setRoots(main_path, if (forms.len > 0) forms[0] else null, extra_roots);
        try e.topAll("", "", forms, null);
    }

    /// Expand the forms of the core library. They are all in the user namespace.
    /// Bring in the core library: from the snapshot of the build, or by
    /// expanding src. Each program needs it, and expanding it costs more than
    /// a small program (ADR 0010).
    pub fn core(e: *Expander, src: []const u8) Error!void {
        if (core_snapshot.len > 0) return e.loadCore(src, core_snapshot, core_code);
        return e.expandCore(src);
    }

    pub fn expandCore(e: *Expander, src: []const u8) Error!void {
        const saved_current = e.current;
        e.current = &e.core_ns;
        defer e.current = saved_current;
        e.library = "clojure.core";
        defer e.library = null;
        const read_forms = try e.read("core.clj", src);
        for (read_forms.forms, read_forms.starts) |f, start| {
            // The runtime has its own version of some functions of the library.
            if (f == .list and f.list.len > 1 and isCall(f.list, "defn") and f.list[1] == .symbol) {
                const sym = f.list[1].symbol;
                const skip = for (native_names) |n| {
                    if (eq(n, sym) and !eq(n, "str") and !eq(n, "format") and !eq(n, "string/join") and !eq(n, "string/replace") and !eq(n, "string/replace-first")) break true;
                } else false;
                if (skip) continue;
            }
            e.at = .{ .file = "core.clj", .src = src, .pos = start };
            e.top(f) catch |err| {
                if (e.where == null) e.where = e.at;
                return err;
            };
        }
        e.at = null;
        e.core_done = true;
        // A copy: `out` grows, and its memory moves.
        e.runner.core = try e.arena.dupe(Form, e.out.items);
        e.macro_synced = e.out.items.len;
    }

    /// The name of `(def name data)` where the data is a literal without any call: constants,
    /// and vectors, maps and sets of data, and quoted forms. Running it has no effect.
    fn constantName(form: Form) ?[]const u8 {
        if (form != .list or form.list.len != 3 or form.list[0] != .symbol or form.list[1] != .symbol) return null;
        const head = form.list[0].symbol;
        if (!std.mem.eql(u8, head, "def") and !std.mem.eql(u8, head, "def-")) return null;
        return if (constantData(form.list[2])) form.list[1].symbol else null;
    }

    fn constantData(form: Form) bool {
        return switch (form) {
            .nil, .bool, .int, .float, .string, .keyword => true,
            .vector, .map, .set => |items| for (items) |x| {
                if (!constantData(x)) break false;
            } else true,
            .list => |items| items.len > 0 and items[0] == .symbol and std.mem.eql(u8, items[0].symbol, "quote"),
            else => false,
        };
    }

    /// Give the runner the definitions of the program that are new. A macro can call them.
    /// Only definitions that have no effect when they run are given: the ones that the
    /// pruner may drop, and constant data.
    fn syncProgram(e: *Expander) Allocator.Error!void {
        const items = e.out.items;
        for (items[e.macro_synced..]) |f| {
            if (removableName(f) orelse constantName(f)) |name| try e.runner.addProgramForm(name, f);
        }
        e.macro_synced = items.len;
    }

    /// The state that expanding the core library leaves, as bytes for
    /// loadCore: the counters, the names of the macros and globals, and an
    /// indexed list of the encoded core forms so `loadCore` can defer decoding
    /// each form until `pruneUnused` determines that the program uses it.
    /// The macro functions themselves are compiled into `core_code` (ADR 0010).
    /// Numbers are u32, little-endian. A string is its length, then its bytes.
    pub fn writeCore(e: *Expander, gpa: Allocator, out: *std.ArrayList(u8)) codec.EncodeError!void {
        const W = struct {
            fn int(o: *std.ArrayList(u8), a: Allocator, n: usize) Allocator.Error!void {
                var b: [4]u8 = undefined;
                std.mem.writeInt(u32, &b, @intCast(n), .little);
                try o.appendSlice(a, &b);
            }
            fn str(o: *std.ArrayList(u8), a: Allocator, x: []const u8) Allocator.Error!void {
                try int(o, a, x.len);
                try o.appendSlice(a, x);
            }
        };
        try W.int(out, gpa, e.gensym_counter);
        try W.int(out, gpa, e.macros.count());
        var mit = e.macros.keyIterator();
        while (mit.next()) |k| try W.str(out, gpa, k.*);
        try W.int(out, gpa, e.globals.count());
        var git = e.globals.keyIterator();
        while (git.next()) |k| try W.str(out, gpa, k.*);
        try W.int(out, gpa, e.out.items.len);
        var form_buf: std.ArrayList(u8) = .empty;
        defer form_buf.deinit(gpa);
        for (e.out.items, e.out_at.items, e.out_ns.items) |f, at, ns| {
            // All are of clojure.core, at a position in core.clj (0: none).
            std.debug.assert(ns != null and eq(ns.?, "clojure.core"));
            try W.int(out, gpa, if (at) |a| a.pos + 1 else 0);
            try out.append(gpa, @intFromBool(definedName(f) != null));
            try W.str(out, gpa, removableName(f) orelse "");
            form_buf.clearRetainingCapacity();
            try codec.encode(gpa, &form_buf, f);
            try W.str(out, gpa, form_buf.items);
        }
    }

    /// The state of writeCore back, with `code` holding the pre-compiled core
    /// library and macros. `src` is core.clj, for the positions. Core forms
    /// stay encoded in `core_entries` and are decoded lazily (zero-copy) only
    /// when referenced by the program; `bytes` must live as long as the expander.
    pub fn loadCore(e: *Expander, src: []const u8, bytes: []const u8, code: []const u8) Allocator.Error!void {
        e.readCore(src, bytes, code) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // The build made the bytes, so this is a fault of clozy.
            else => @panic("the snapshot of the core library is damaged"),
        };
    }

    fn readCore(e: *Expander, src: []const u8, bytes: []const u8, code: []const u8) (codec.DecodeError || Error)!void {
        const R = struct {
            fn byte(r: *codec.Reader) codec.DecodeError!u8 {
                if (r.at >= r.bytes.len) return error.BadBytes;
                defer r.at += 1;
                return r.bytes[r.at];
            }
            fn int(r: *codec.Reader) codec.DecodeError!u32 {
                if (r.at + 4 > r.bytes.len) return error.BadBytes;
                defer r.at += 4;
                return std.mem.readInt(u32, r.bytes[r.at..][0..4], .little);
            }
            fn str(r: *codec.Reader) codec.DecodeError![]const u8 {
                const n = try int(r);
                if (r.at + n > r.bytes.len) return error.BadBytes;
                defer r.at += n;
                return r.bytes[r.at..][0..n];
            }
        };
        var r: codec.Reader = .{ .bytes = bytes };
        e.gensym_counter = try R.int(&r);
        const n_macros = try R.int(&r);
        try e.macros.ensureUnusedCapacity(e.arena, n_macros);
        for (0..n_macros) |_| {
            const name = try R.str(&r);
            e.macros.putAssumeCapacity(name, {});
            if (std.mem.startsWith(u8, name, core_prefix) and name.len > core_prefix.len) {
                try e.core_ns.defs.put(e.arena, name[core_prefix.len..], false);
            }
        }
        const n_globals = try R.int(&r);
        try e.globals.ensureUnusedCapacity(e.arena, n_globals);
        for (0..n_globals) |_| {
            const name = try R.str(&r);
            e.globals.putAssumeCapacity(name, {});
            if (std.mem.startsWith(u8, name, core_prefix) and name.len > core_prefix.len) {
                try e.core_ns.defs.put(e.arena, name[core_prefix.len..], false);
            }
        }
        const n = try R.int(&r);
        const entries = try e.arena.alloc(CoreEntry, n);
        for (entries) |*entry| {
            entry.* = .{
                .pos = try R.int(&r),
                .is_def = (try R.byte(&r)) != 0,
                .removable = try R.str(&r),
                .bytes = try R.str(&r),
            };
        }
        if (r.at != bytes.len) return error.BadBytes;
        e.core_done = true;
        e.core_entries = entries;
        e.core_src = src;
        e.runner.core_code = code;
        if (code.len == 0) {
            const decoded = try e.arena.alloc(Form, entries.len);
            for (entries, decoded) |ce, *slot| slot.* = try decodeCoreEntry(e.arena, ce);
            e.runner.core = decoded;
        }
    }

    pub const Checkpoint = struct {
        current: *Namespace,
        current_state: @FieldType(Namespace, "state"),
        out_len: usize,
        loaded_len: usize,
        macro_synced: usize,
        use_len: usize,
    };

    /// The output of one REPL form. The output of a top-level ns or require
    /// can end with a form of a required library, but the form itself gives
    /// nil.
    pub const ReplStep = struct {
        forms: []const Form,
        positions: []const ?Location,
        namespaces: []const ?[]const u8,
        /// True for a top-level ns or require.
        returns_nil: bool,
    };

    pub fn currentNamespace(e: *const Expander) []const u8 {
        return e.current.name;
    }

    pub fn checkpoint(e: *Expander) Checkpoint {
        return .{
            .current = e.current,
            .current_state = e.current.state,
            .out_len = e.out.items.len,
            .loaded_len = e.loaded.items.len,
            .macro_synced = e.macro_synced,
            .use_len = e.use_log.items.len,
        };
    }

    /// Undo any forms emitted, namespaces loaded, or namespace switch made
    /// since `cp`.
    pub fn rollback(e: *Expander, cp: Checkpoint) void {
        e.unload(cp);
        e.out.shrinkRetainingCapacity(cp.out_len);
        e.out_at.shrinkRetainingCapacity(cp.out_len);
        e.out_ns.shrinkRetainingCapacity(cp.out_len);
        e.macro_synced = cp.macro_synced;
        while (e.use_log.items.len > cp.use_len) {
            const use = e.use_log.pop().?;
            const count = use.ns.unprefixed_uses.getPtr(use.name).?;
            count.* -= 1;
            if (count.* == 0) _ = use.ns.unprefixed_uses.remove(use.name);
        }
        e.current = cp.current;
        e.current.state = cp.current_state;
    }

    /// Mark the libraries loaded since `cp` as not loaded, so that the next
    /// require loads them again. The REPL calls this when their code throws.
    pub fn unload(e: *Expander, cp: Checkpoint) void {
        for (e.loaded.items[cp.loaded_len..]) |ns_name| {
            if (e.namespaces.get(ns_name)) |ns| ns.state = .declared;
        }
        e.loaded.shrinkRetainingCapacity(cp.loaded_len);
    }

    /// Expand one top-level form in a REPL session.
    pub fn replForm(e: *Expander, file: []const u8, src: []const u8, form: Form, start: usize) Error!ReplStep {
        e.where = null;
        e.message = "";
        e.library = null;
        const saved = e.checkpoint();
        errdefer e.rollback(saved);
        const saved_at = e.at;
        defer e.at = saved_at;
        e.at = .{ .file = file, .src = src, .pos = start };
        const resolved = e.autoKeywords(form) catch |err| {
            if (e.where == null) e.where = e.at;
            return err;
        };
        const is_ns = resolved == .list and resolved.list.len > 0 and resolved.list[0] == .symbol and eq(resolved.list[0].symbol, "ns");
        const is_req = resolved == .list and resolved.list.len > 0 and resolved.list[0] == .symbol and eq(resolved.list[0].symbol, "require");
        e.top(resolved) catch |err| {
            if (e.where == null) e.where = e.at;
            return err;
        };
        // A namespace created interactively is ready to be required from another namespace.
        if (is_ns) e.current.state = .loaded;
        return .{
            .forms = e.out.items[saved.out_len..],
            .positions = e.out_at.items[saved.out_len..],
            .namespaces = e.out_ns.items[saved.out_len..],
            .returns_nil = is_ns or is_req,
        };
    }

    fn top(e: *Expander, form: Form) Error!void {
        if (form == .list and form.list.len > 0 and form.list[0] == .symbol) {
            const head = form.list[0].symbol;
            if (eq(head, "ns")) return e.nsForm(form.list[1..]);
            if (eq(head, "require")) return e.requireForm(form.list[1..]);
        }
        const expanded = try e.expand(form);
        if (expanded == .nil) return;
        try e.appendTop(expanded);
    }

    fn appendTop(e: *Expander, form: Form) Error!void {
        if (form == .list and form.list.len > 0 and form.list[0] == .symbol and eq(form.list[0].symbol, "do")) {
            if (form.list.len == 1) return e.emitOut(.nil);
            for (form.list[1..]) |item| try e.appendTop(item);
            return;
        }
        try e.emitOut(form);
    }

    fn emitOut(e: *Expander, form: Form) Error!void {
        try e.out.append(e.arena, form);
        try e.out_at.append(e.arena, e.at);
        try e.out_ns.append(e.arena, e.library);
    }

    // Expansion

    /// Walk chained `DeftypeScope`s for references to uncaptured outer locals.
    /// Under cached `reify`, marks every enclosing `reify` up to the matching scope
    /// as escaped so they fall back to non-cached expansion. Under `deftype` (with no
    /// matching global), reports a compile error.
    fn checkEscapedOuter(e: *Expander, s: []const u8) Error!?[]const u8 {
        var cur = e.deftype_scope;
        while (cur) |scope| : (cur = scope.parent) {
            for (scope.outer_locals) |loc| {
                if (eq(loc.name, s)) {
                    if (scope.escaped_local != null) {
                        var mark = e.deftype_scope;
                        while (mark) |m| : (mark = m.parent) {
                            if (m.escaped_local) |flag| flag.* = true;
                            if (m == scope) break;
                        }
                        return loc.renamed;
                    }
                    if (e.resolveName(s) == null) {
                        e.diag("deftype method body cannot refer to local {s}", .{s});
                        return error.BadForm;
                    }
                }
            }
        }
        return null;
    }

    pub fn expand(e: *Expander, form: Form) Error!Form {
        switch (form) {
            .nil, .bool, .int, .float, .string, .keyword => return form,
            .symbol => |s| {
                if (e.localName(s)) |renamed| return .{ .symbol = renamed };
                if (e.deftype_scope) |scope| {
                    for (scope.fields, 0..) |field, idx| {
                        if (field.mutable and eq(field.name, s)) {
                            return e.call(core_prefix ++ "%field-get-idx", &.{ .{ .symbol = scope.self_sym }, .{ .int = @intCast(idx) } });
                        }
                    }
                    if (try e.checkEscapedOuter(s)) |renamed| return .{ .symbol = renamed };
                }
                return .{ .symbol = try e.useName(s) };
            },
            .vector, .map, .set, .list => |items| {
                errdefer e.locate(items);
                const out: Form = switch (form) {
                    .vector => .{ .vector = try e.expandAll(items) },
                    .map => .{ .map = try e.expandAll(items) },
                    .set => .{ .set = try e.expandAll(items) },
                    else => try e.expandList(items),
                };
                try e.carrySpan(items, out);
                return out;
            },
        }
    }

    /// The expansion of a form is a new list. Give it the source place of the form it came
    /// from, so that code generation can tell where a call is. A list that already has
    /// a place (a call that a macro gave) keeps it.
    fn carrySpan(e: *Expander, from: []const Form, to: Form) Error!void {
        const items = switch (to) {
            .list, .vector, .map, .set => |x| x,
            else => return,
        };
        if (from.len == 0 or items.len == 0 or items.ptr == from.ptr) return;
        const where = e.spans.get(@intFromPtr(from.ptr)) orelse return;
        const entry = try e.spans.getOrPut(e.arena, @intFromPtr(items.ptr));
        if (!entry.found_existing) entry.value_ptr.* = where;
    }

    fn expandAll(e: *Expander, items: []const Form) Error![]const Form {
        const out = try e.arena.alloc(Form, items.len);
        for (items, out) |x, *o| o.* = try e.expand(x);
        return out;
    }

    fn expandBody(e: *Expander, forms: []const Form) Error![]const Form {
        return e.expandAll(forms);
    }

    fn expandList(e: *Expander, items: []const Form) Error!Form {
        if (items.len == 0) return e.call("quote", &.{.{ .list = &.{} }});
        if (items[0] == .symbol and (!e.isLocal(items[0].symbol) or isCoreForm(items))) {
            const head = items[0].symbol;
            if (e.deftype_scope != null and !isSpecialForm(head)) {
                if (try e.checkEscapedOuter(head) != null) {
                    return .{ .list = try e.expandAll(items) };
                }
            }
            const args = items[1..];
            if (eq(head, "quote")) return .{ .list = items };
            if (eq(head, "syntax-quote")) {
                if (args.len != 1) return error.BadForm;
                var gs: Gensyms = .{};
                return e.syntaxQuote(args[0], &gs);
            }
            if (eq(head, "if") or eq(head, "do") or eq(head, "recur") or eq(head, "%maybe-global")) return e.call(head, try e.expandAll(args));
            if (eq(head, "let")) return e.letForm(args);
            if (eq(head, "loop")) return e.loopForm(args);
            if (eq(head, "fn")) return e.fnForm(args);
            if (eq(head, "def") or eq(head, "def-")) return e.defForm(args, eq(head, "def-"));
            if (eq(head, "%defonce")) return e.defonceForm(args);
            if (eq(head, "defn") or eq(head, "defn-")) return e.defnForm(args, eq(head, "defn-"));
            if (eq(head, "defmacro")) return e.defmacroForm(args);
            if (eq(head, "defprotocol")) return e.defprotocolForm(args);
            if (eq(head, "deftype")) return e.deftypeForm(args, false);
            if (eq(head, "defrecord")) return e.deftypeForm(args, true);
            if (eq(head, "reify")) return e.reifyForm(args);
            if (eq(head, "new")) return e.newForm(args);
            if (eq(head, "set!")) return e.setForm(args);
            if (eq(head, "try")) return e.tryForm(args);
            if (eq(head, "ns") or eq(head, "require")) {
                if (eq(head, "ns")) try e.nsForm(args) else try e.requireForm(args);
                return .nil;
            }
            if (eq(head, "unquote") or eq(head, "unquote-splicing")) return error.BadForm;
            // clozy has no vars. #'x reads as (var x), which fails when it runs, so
            // that the rest of the file still works.
            if (eq(head, "var")) {
                if (args.len != 1 or args[0] != .symbol) return error.BadForm;
                return e.unsupported("var");
            }
            if (eq(head, "%unsupported")) {
                if (args.len != 1 or args[0] != .string) return error.BadForm;
                return e.unsupported(args[0].string);
            }
            // (.-field obj) reads a field of a deftype instance.
            if (head.len > 2 and head[0] == '.' and head[1] == '-') {
                if (args.len != 1) return error.BadForm;
                return e.call(core_prefix ++ "%field-get", &.{ try e.expand(args[0]), .{ .keyword = head[2..] } });
            }
            // (Type. args...) is shorthand for (new Type args...).
            if (head.len > 1 and head[0] != '.' and head[head.len - 1] == '.') {
                const type_sym: Form = .{ .symbol = head[0 .. head.len - 1] };
                const new_args = try e.arena.alloc(Form, 1 + args.len);
                new_args[0] = type_sym;
                @memcpy(new_args[1..], args);
                return e.newForm(new_args);
            }
            const full = try e.useName(head);
            if (e.macros.contains(full)) return e.useMacro(full, items);
            return .{ .list = try e.expandAll(items) };
        }
        return .{ .list = try e.expandAll(items) };
    }

    // Bindings

    fn defaultFor(defaults: []const Form, name: []const u8) ?Form {
        var i: usize = 0;
        while (i + 1 < defaults.len) : (i += 2) {
            if (defaults[i] == .symbol and eq(defaults[i].symbol, name)) return defaults[i + 1];
        }
        return null;
    }

    /// Add the pairs `symbol value` that bind `pattern` to the value of the
    /// already expanded form `source`. Each new name is a local from then on.
    fn bindPattern(e: *Expander, pattern: Form, source: Form, out: *std.ArrayList(Form)) Error!void {
        switch (pattern) {
            .symbol => |s| {
                try out.append(e.arena, .{ .symbol = try e.bindLocal(s) });
                try out.append(e.arena, source);
            },
            .vector => |items| {
                const g: Form = .{ .symbol = try e.gensymName("vec") };
                try e.bindPattern(g, source, out);
                var index: i64 = 0;
                var i: usize = 0;
                while (i < items.len) {
                    const item = items[i];
                    if (item == .symbol and eq(item.symbol, "&")) {
                        if (i + 2 != items.len and !(i + 4 == items.len and isKeyword(items[i + 2], "as"))) return error.BadForm;
                        try e.bindPattern(items[i + 1], try e.call(core_prefix ++ "nthnext", &.{ g, .{ .int = index } }), out);
                        i += 2;
                    } else if (isKeyword(item, "as")) {
                        if (i + 1 >= items.len) return error.BadForm;
                        try e.bindPattern(items[i + 1], g, out);
                        i += 2;
                    } else {
                        try e.bindPattern(item, try e.call(core_prefix ++ "nth", &.{ g, .{ .int = index }, .nil }), out);
                        index += 1;
                        i += 1;
                    }
                }
            },
            .map => |items| {
                const g: Form = .{ .symbol = try e.gensymName("map") };
                // Only a seq needs %destructure-map, so a map pays for one test.
                const subject: Form = .{ .symbol = try e.gensymName("val") };
                try e.bindPattern(subject, source, out);
                const select = try e.call("if", &.{
                    try e.call(core_prefix ++ "seq?", &.{subject}),
                    try e.call(core_prefix ++ "%destructure-map", &.{subject}),
                    subject,
                });
                try e.bindPattern(g, select, out);
                var defaults: []const Form = &.{};
                var i: usize = 0;
                while (i + 1 < items.len) : (i += 2) {
                    if (isKeyword(items[i], "or")) {
                        if (items[i + 1] != .map) return error.BadForm;
                        defaults = items[i + 1].map;
                    }
                }
                i = 0;
                while (i + 1 < items.len) : (i += 2) {
                    const key = items[i];
                    const value = items[i + 1];
                    if (isKeyword(key, "or")) continue;
                    if (isKeyword(key, "as")) {
                        try e.bindPattern(value, g, out);
                    } else if (isKeyword(key, "keys") or isKeyword(key, "strs") or isKeyword(key, "syms")) {
                        if (value != .vector) return error.BadForm;
                        for (value.vector) |name| {
                            if (name != .symbol) return error.BadForm;
                            // The prefix of a syntax-quote is not part of the key.
                            const stripped = stripCorePrefix(name.symbol);
                            const lookup: Form = if (isKeyword(key, "keys"))
                                .{ .keyword = stripped }
                            else if (isKeyword(key, "strs"))
                                .{ .string = stripped }
                            else
                                try e.call("quote", &.{name});
                            // As in Clojure, foo/bar looks up foo/bar and binds bar.
                            // A name with the prefix stays whole, so the uses in the macro find it.
                            const local: Form = if (stripped.ptr != name.symbol.ptr) name else .{ .symbol = unqualified(name.symbol) };
                            try e.bindPattern(local, try e.getForm(g, lookup, defaultFor(defaults, local.symbol)), out);
                        }
                    } else {
                        const default = if (key == .symbol) defaultFor(defaults, key.symbol) else null;
                        try e.bindPattern(key, try e.getForm(g, try e.expand(value), default), out);
                    }
                }
            },
            else => return error.BadForm,
        }
    }

    /// The name without the prefix that a syntax-quote writes for a core global.
    fn stripCorePrefix(name: []const u8) []const u8 {
        if (std.mem.startsWith(u8, name, core_prefix) and name.len > core_prefix.len) return name[core_prefix.len..];
        return name;
    }

    /// The name part of a symbol: bar for foo/bar. The symbol / is a name.
    fn unqualified(name: []const u8) []const u8 {
        const slash = std.mem.lastIndexOfScalar(u8, name, '/') orelse return name;
        if (slash == 0 or slash + 1 == name.len) return name;
        return name[slash + 1 ..];
    }

    fn getForm(e: *Expander, coll: Form, key: Form, default: ?Form) Error!Form {
        if (default) |d| return e.call(core_prefix ++ "get", &.{ coll, key, try e.expand(d) });
        return e.call(core_prefix ++ "get", &.{ coll, key });
    }

    fn letForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len == 0 or args[0] != .vector or args[0].vector.len % 2 != 0) return error.BadForm;
        const saved = e.locals.items.len;
        defer e.locals.shrinkRetainingCapacity(saved);
        var pairs: std.ArrayList(Form) = .empty;
        const v = args[0].vector;
        var i: usize = 0;
        while (i < v.len) : (i += 2) try e.bindPattern(v[i], try e.expand(v[i + 1]), &pairs);
        const body = try e.expandBody(args[1..]);
        return e.callWithBindings("let", pairs.items, body);
    }

    fn callWithBindings(e: *Expander, head: []const u8, pairs: []const Form, body: []const Form) Error!Form {
        const items = try e.arena.alloc(Form, 2 + body.len);
        items[0] = .{ .symbol = head };
        items[1] = .{ .vector = pairs };
        @memcpy(items[2..], body);
        return .{ .list = items };
    }

    /// With a pattern among the bindings, as in Clojure: a let takes the values
    /// and the patterns apart in order, so a later value sees the names of an
    /// earlier pattern. The loop binds only plain names. A let inside the loop
    /// takes the patterns apart again, from the values of each round. A plain
    /// name is its own loop name, so a pattern before it can change its value
    /// here, as in the loop macro of Clojure.
    fn loopForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len == 0 or args[0] != .vector or args[0].vector.len % 2 != 0) return error.BadForm;
        const v = args[0].vector;
        var has_pattern = false;
        for (0..v.len / 2) |k| if (v[2 * k] != .symbol) {
            has_pattern = true;
        };
        if (has_pattern) {
            var outer: std.ArrayList(Form) = .empty;
            var names: std.ArrayList(Form) = .empty;
            var inner: std.ArrayList(Form) = .empty;
            for (0..v.len / 2) |k| {
                const pattern = v[2 * k];
                const g: Form = if (pattern == .symbol) pattern else .{ .symbol = try e.gensymName("loop") };
                try outer.appendSlice(e.arena, &.{ g, v[2 * k + 1] });
                if (pattern != .symbol) try outer.appendSlice(e.arena, &.{ pattern, g });
                try names.appendSlice(e.arena, &.{ g, g });
                try inner.appendSlice(e.arena, &.{ pattern, g });
            }
            const inner_let = try e.arena.alloc(Form, 2 + args.len - 1);
            inner_let[0] = .{ .symbol = "let" };
            inner_let[1] = .{ .vector = inner.items };
            @memcpy(inner_let[2..], args[1..]);
            const loop_form: Form = .{ .list = &.{ .{ .symbol = "loop" }, .{ .vector = names.items }, .{ .list = inner_let } } };
            return e.expand(.{ .list = &.{ .{ .symbol = "let" }, .{ .vector = outer.items }, loop_form } });
        }
        const saved = e.locals.items.len;
        defer e.locals.shrinkRetainingCapacity(saved);
        var plain: std.ArrayList(Form) = .empty;
        var i: usize = 0;
        while (i < v.len) : (i += 2) {
            const init_value = try e.expand(v[i + 1]);
            // The name is in scope for the next value, and for the body.
            try plain.append(e.arena, .{ .symbol = try e.bindLocal(v[i].symbol) });
            try plain.append(e.arena, init_value);
        }
        const body = try e.expandBody(args[1..]);
        return e.callWithBindings("loop", plain.items, body);
    }

    // Functions

    const Arity = struct { params: []const Form, body: []const Form };

    fn parseArities(e: *Expander, args: []const Form) Error![]const Arity {
        var rest = args;
        if (rest.len > 0 and rest[0] == .string) rest = rest[1..];
        if (rest.len > 0 and rest[0] == .map) rest = rest[1..];
        if (rest.len == 0) return error.BadForm;
        var out: std.ArrayList(Arity) = .empty;
        if (rest[0] == .vector) {
            try out.append(e.arena, .{ .params = rest[0].vector, .body = rest[1..] });
        } else {
            // Multi-arity defn and defmacro allow an attr-map after the arities.
            if (rest.len > 1 and rest[rest.len - 1] == .map) rest = rest[0 .. rest.len - 1];
            for (rest) |clause| {
                if (clause != .list or clause.list.len == 0 or clause.list[0] != .vector) return error.BadForm;
                try out.append(e.arena, .{ .params = clause.list[0].vector, .body = clause.list[1..] });
            }
        }
        return out.items;
    }

    fn wrapPrePost(e: *Expander, body_forms: []const Form) Error![]const Form {
        if (body_forms.len < 2 or body_forms[0] != .map) return body_forms;
        const cond_map = body_forms[0].map;
        var pre: ?[]const Form = null;
        var post: ?[]const Form = null;
        var i: usize = 0;
        while (i + 1 < cond_map.len) : (i += 2) {
            if (cond_map[i] == .keyword) {
                if (eq(cond_map[i].keyword, "pre")) {
                    if (cond_map[i + 1] != .vector) {
                        e.diag(":pre condition must be a vector", .{});
                        return error.BadForm;
                    }
                    pre = cond_map[i + 1].vector;
                } else if (eq(cond_map[i].keyword, "post")) {
                    if (cond_map[i + 1] != .vector) {
                        e.diag(":post condition must be a vector", .{});
                        return error.BadForm;
                    }
                    post = cond_map[i + 1].vector;
                }
            }
        }
        // Drop the leading condition map, even if it has neither :pre nor :post.
        var inner = body_forms[1..];
        if (post) |posts| {
            const do_form = try e.arena.alloc(Form, 1 + inner.len);
            do_form[0] = .{ .symbol = "do" };
            @memcpy(do_form[1..], inner);
            const bindings = try e.arena.alloc(Form, 2);
            bindings[0] = .{ .symbol = "%" };
            bindings[1] = .{ .list = do_form };
            const let_form = try e.arena.alloc(Form, 2 + posts.len + 1);
            let_form[0] = .{ .symbol = "let" };
            let_form[1] = .{ .vector = bindings };
            for (posts, 0..) |p, idx| {
                let_form[2 + idx] = .{ .list = try e.arena.dupe(Form, &.{ .{ .symbol = "clojure.core/assert" }, p }) };
            }
            let_form[2 + posts.len] = .{ .symbol = "%" };
            const only = try e.arena.alloc(Form, 1);
            only[0] = .{ .list = let_form };
            inner = only;
        }
        if (pre) |pres| {
            const combined = try e.arena.alloc(Form, pres.len + inner.len);
            for (pres, 0..) |p, idx| {
                combined[idx] = .{ .list = try e.arena.dupe(Form, &.{ .{ .symbol = "clojure.core/assert" }, p }) };
            }
            @memcpy(combined[pres.len..], inner);
            inner = combined;
        }
        return inner;
    }

    /// The forms of the arities of a function, expanded: `[params] body...`,
    /// or several lists `([params] body...)`.
    fn expandArities(e: *Expander, arities: []const Arity, self_name: ?Local) Error![]const Form {
        var out: std.ArrayList(Form) = .empty;
        for (arities) |ar| {
            const saved = e.locals.items.len;
            defer e.locals.shrinkRetainingCapacity(saved);
            if (self_name) |n| try e.locals.append(e.arena, n);
            // A pattern becomes a plain name, and a let takes the value apart.
            var names: std.ArrayList(Form) = .empty;
            var patterns: std.ArrayList(Form) = .empty;
            for (ar.params) |p| {
                if (p == .symbol) {
                    try names.append(e.arena, .{ .symbol = try e.bindLocal(p.symbol) });
                } else {
                    const g: Form = .{ .symbol = try e.gensymName("arg") };
                    try names.append(e.arena, g);
                    _ = try e.bindLocal(g.symbol);
                    try patterns.append(e.arena, p);
                    try patterns.append(e.arena, g);
                }
            }
            var body_forms = try e.wrapPrePost(ar.body);
            if (patterns.items.len > 0) {
                const wrapped = try e.arena.alloc(Form, 2 + body_forms.len);
                wrapped[0] = .{ .symbol = "let" };
                wrapped[1] = .{ .vector = patterns.items };
                @memcpy(wrapped[2..], body_forms);
                const only = try e.arena.alloc(Form, 1);
                only[0] = .{ .list = wrapped };
                body_forms = only;
            }
            const body = try e.expandBody(body_forms);
            const clause = try e.arena.alloc(Form, 1 + body.len);
            clause[0] = .{ .vector = names.items };
            @memcpy(clause[1..], body);
            if (arities.len == 1) return clause;
            try out.append(e.arena, .{ .list = clause });
        }
        return out.items;
    }

    fn fnForm(e: *Expander, args: []const Form) Error!Form {
        var rest = args;
        var name: ?Local = null;
        if (rest.len > 0 and rest[0] == .symbol) {
            // Every arity has the same name for the function, in the output too.
            const saved = e.locals.items.len;
            const renamed = try e.bindLocal(rest[0].symbol);
            e.locals.shrinkRetainingCapacity(saved);
            name = .{ .name = rest[0].symbol, .renamed = renamed };
            rest = rest[1..];
        }
        const arities = try e.parseArities(rest);
        const body = try e.expandArities(arities, name);
        const items = try e.arena.alloc(Form, (if (name != null) @as(usize, 2) else 1) + body.len);
        items[0] = .{ .symbol = "fn" };
        var at: usize = 1;
        if (name) |n| {
            items[1] = .{ .symbol = n.renamed };
            at = 2;
        }
        @memcpy(items[at..], body);
        return .{ .list = items };
    }

    /// Record a definition of the current namespace, and give its full name.
    fn define(e: *Expander, quoted: []const u8, private: bool) Error![]const u8 {
        const short = stripCorePrefix(quoted);
        // core.clj defines some string/ functions directly; keep their string/ namespace instead of clojure.core/.
        if (e.current == &e.core_ns and std.mem.startsWith(u8, short, "string/")) {
            try e.globals.put(e.arena, short, {});
            return short;
        }
        if (e.current != &e.core_ns) {
            if (!e.current.defs.contains(short) and e.current.unprefixed_uses.contains(short)) {
                e.diag("{s} is used before its definition in {s}; declare it first", .{ short, e.current.name });
                return error.UsedBeforeDefinition;
            }
        }
        const entry = try e.current.defs.getOrPut(e.arena, short);
        if (!entry.found_existing) entry.value_ptr.* = private;
        const name = try e.qualified(e.current, short);
        try e.globals.put(e.arena, name, {});
        return name;
    }

    fn defForm(e: *Expander, args: []const Form, private: bool) Error!Form {
        if (args.len < 1 or args.len > 3 or args[0] != .symbol) return error.BadForm;
        const name = try e.define(args[0].symbol, private);
        if (args.len == 1) return .nil;
        return e.call("def", &.{ .{ .symbol = name }, try e.expand(args[args.len - 1]) });
    }

    fn defonceForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len != 2 or args[0] != .symbol) return error.BadForm;
        const name = try e.define(args[0].symbol, false);
        return e.call("%defonce", &.{ .{ .symbol = name }, try e.expand(args[1]) });
    }

    fn defnForm(e: *Expander, args: []const Form, private: bool) Error!Form {
        if (args.len < 2 or args[0] != .symbol) return error.BadForm;
        const name = try e.define(args[0].symbol, private);
        const arities = try e.parseArities(args[1..]);
        const body = try e.expandArities(arities, null);
        const items = try e.arena.alloc(Form, 2 + body.len);
        items[0] = .{ .symbol = "defn" };
        items[1] = .{ .symbol = name };
        @memcpy(items[2..], body);
        return .{ .list = items };
    }

    // Protocols, deftype, and reify

    fn newForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len < 1) return error.BadForm;
        var expanded = try e.expandAll(args);
        // A record has a hidden last field, the extension map. (Name. a b) leaves it
        // nil, and (Name. a b meta ext) drops the metadata, which clozy does not keep.
        if (args[0] == .symbol and !e.isLocal(args[0].symbol)) {
            const full = e.globalName(args[0].symbol) catch args[0].symbol;
            if (e.records.get(full)) |n| {
                if (args.len == 1 + n) {
                    const with_ext = try e.arena.alloc(Form, args.len + 1);
                    @memcpy(with_ext[0..args.len], expanded);
                    with_ext[args.len] = .nil;
                    expanded = with_ext;
                } else if (args.len == 3 + n) {
                    const without_meta = try e.arena.alloc(Form, args.len - 1);
                    @memcpy(without_meta[0 .. n + 1], expanded[0 .. n + 1]);
                    without_meta[n + 1] = expanded[n + 2];
                    expanded = without_meta;
                }
            }
        }
        return e.call(core_prefix ++ "%new-instance", expanded);
    }

    fn setForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len != 2) return error.BadForm;
        if (args[0] == .symbol) {
            const name = args[0].symbol;
            if (!e.isLocal(name)) {
                if (e.deftype_scope) |scope| {
                    for (scope.fields, 0..) |field, idx| {
                        if (field.mutable and eq(field.name, name)) {
                            return e.call(core_prefix ++ "%field-set-idx!", &.{
                                .{ .symbol = scope.self_sym },
                                .{ .int = @intCast(idx) },
                                try e.expand(args[1]),
                            });
                        }
                    }
                }
            }
            e.diag("cannot set! {s}", .{name});
            return error.BadForm;
        }
        if (args[0] == .list and args[0].list.len == 2 and args[0].list[0] == .symbol) {
            const head = args[0].list[0].symbol;
            if (head.len > 2 and head[0] == '.' and head[1] == '-') {
                return e.call(core_prefix ++ "%field-set!", &.{
                    try e.expand(args[0].list[1]),
                    .{ .keyword = head[2..] },
                    try e.expand(args[1]),
                });
            }
        }
        return error.BadForm;
    }

    fn defprotocolForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len < 1 or args[0] != .symbol) return error.BadForm;
        const proto_short = stripCorePrefix(args[0].symbol);
        var rest = args[1..];
        if (rest.len > 0 and rest[0] == .string) rest = rest[1..];
        while (rest.len >= 2 and rest[0] == .keyword) rest = rest[2..];

        const proto_name = try e.define(proto_short, false);

        const MethodDecl = struct {
            short: []const u8,
            full: []const u8,
            tbl: []const u8,
            arities: []const usize,
        };
        var methods: std.ArrayList(MethodDecl) = .empty;

        for (rest) |item| {
            if (item != .list or item.list.len < 2 or item.list[0] != .symbol) {
                e.diag("defprotocol method must be (name [this ...] ...)", .{});
                return error.BadForm;
            }
            const m_short = unqualified(item.list[0].symbol);
            var sigs = item.list[1..];
            if (sigs.len > 0 and sigs[sigs.len - 1] == .string) sigs = sigs[0 .. sigs.len - 1];
            if (sigs.len == 0) {
                e.diag("defprotocol method {s} requires at least one arity", .{m_short});
                return error.BadForm;
            }
            var arities: std.ArrayList(usize) = .empty;
            for (sigs) |sig| {
                if (sig != .vector or sig.vector.len == 0) {
                    e.diag("defprotocol method {s} requires a parameter vector with at least one parameter", .{m_short});
                    return error.BadForm;
                }
                for (sig.vector) |p| {
                    if (p == .symbol and eq(p.symbol, "&")) {
                        e.diag("defprotocol method {s} cannot be variadic", .{m_short});
                        return error.BadForm;
                    }
                }
                for (arities.items) |prev| {
                    if (prev == sig.vector.len) {
                        e.diag("duplicate arity for defprotocol method {s}", .{m_short});
                        return error.BadForm;
                    }
                }
                try arities.append(e.arena, sig.vector.len);
            }
            const m_full = try e.define(m_short, false);
            const tbl_short = try std.fmt.allocPrint(e.arena, "%proto-tbl-{s}-{s}", .{ proto_short, m_short });
            const tbl_full = try e.define(tbl_short, true);
            try methods.append(e.arena, .{
                .short = m_short,
                .full = m_full,
                .tbl = tbl_full,
                .arities = arities.items,
            });
        }

        var do_items: std.ArrayList(Form) = .empty;
        try do_items.append(e.arena, .{ .symbol = "do" });

        // (def- <tbl> (atom {})) for each method
        for (methods.items) |m| {
            const atom_call = try e.call(core_prefix ++ "atom", &.{.{ .map = &.{} }});
            try do_items.append(e.arena, try e.call("def-", &.{ .{ .symbol = m.tbl }, atom_call }));
        }

        // (def <proto> (%new-protocol '<proto> {:m1 {:name 'm1 :table <tbl1>} ...}))
        const sigs_map = try e.arena.alloc(Form, methods.items.len * 2);
        for (methods.items, 0..) |m, idx| {
            sigs_map[idx * 2] = .{ .keyword = m.short };
            const entry = try e.arena.alloc(Form, 4);
            entry[0] = .{ .keyword = "name" };
            entry[1] = try e.call("quote", &.{.{ .symbol = m.short }});
            entry[2] = .{ .keyword = "table" };
            entry[3] = .{ .symbol = m.tbl };
            sigs_map[idx * 2 + 1] = .{ .map = entry };
        }
        const proto_val = try e.call(core_prefix ++ "%new-protocol", &.{
            try e.call("quote", &.{.{ .symbol = proto_name }}),
            .{ .map = sigs_map },
        });
        try do_items.append(e.arena, try e.call("def", &.{ .{ .symbol = proto_name }, proto_val }));

        // (defn <m> ([this ...] ((%proto-lookup <tbl> this <proto> :m) this ...)) ...)
        for (methods.items) |m| {
            var fn_items: std.ArrayList(Form) = .empty;
            try fn_items.append(e.arena, .{ .symbol = "defn" });
            try fn_items.append(e.arena, .{ .symbol = m.full });
            for (m.arities) |arity| {
                const params = try e.arena.alloc(Form, arity);
                params[0] = .{ .symbol = "this__0" };
                for (1..arity) |k| {
                    params[k] = .{ .symbol = try std.fmt.allocPrint(e.arena, "arg__{d}", .{k}) };
                }
                const lookup = try e.call(core_prefix ++ "%proto-lookup", &.{
                    .{ .symbol = m.tbl },
                    params[0],
                    .{ .symbol = proto_name },
                    .{ .keyword = m.short },
                });
                const invoke = try e.arena.alloc(Form, 1 + arity);
                invoke[0] = lookup;
                @memcpy(invoke[1..], params);
                if (m.arities.len == 1) {
                    try fn_items.append(e.arena, .{ .vector = params });
                    try fn_items.append(e.arena, .{ .list = invoke });
                } else {
                    const clause = try e.arena.alloc(Form, 2);
                    clause[0] = .{ .vector = params };
                    clause[1] = .{ .list = invoke };
                    try fn_items.append(e.arena, .{ .list = clause });
                }
            }
            try do_items.append(e.arena, .{ .list = fn_items.items });
        }

        // Return the protocol symbol, matching Clojure.
        try do_items.append(e.arena, try e.call("quote", &.{.{ .symbol = proto_short }}));
        return .{ .list = do_items.items };
    }

    const MethodClause = struct { params: []const Form, body: []const Form };
    const MethodGroup = struct { name: []const u8, clauses: std.ArrayList(MethodClause) };
    const ProtoSpec = struct { proto: Form, methods: []const MethodGroup };

    fn parseProtoSpecs(e: *Expander, specs: []const Form) Error![]const ProtoSpec {
        var out: std.ArrayList(ProtoSpec) = .empty;
        var i: usize = 0;
        while (i < specs.len) {
            if (specs[i] != .symbol) {
                e.diag("expected protocol name", .{});
                return error.BadForm;
            }
            const proto = specs[i];
            i += 1;
            var groups: std.ArrayList(MethodGroup) = .empty;
            while (i < specs.len and specs[i] == .list) : (i += 1) {
                const m = specs[i].list;
                if (m.len < 2 or m[0] != .symbol or m[1] != .vector or m[1].vector.len == 0) {
                    e.diag("invalid protocol method implementation", .{});
                    return error.BadForm;
                }
                const mname = unqualified(m[0].symbol);
                const params = m[1].vector;
                for (params) |p| {
                    if (p == .symbol and eq(p.symbol, "&")) {
                        e.diag("protocol method {s} cannot be variadic", .{mname});
                        return error.BadForm;
                    }
                }
                var target_idx: ?usize = null;
                for (groups.items, 0..) |g, gi| {
                    if (eq(g.name, mname)) {
                        for (g.clauses.items) |prev| {
                            if (prev.params.len == params.len) {
                                e.diag("duplicate arity for method {s}", .{mname});
                                return error.BadForm;
                            }
                        }
                        target_idx = gi;
                        break;
                    }
                }
                if (target_idx) |gi| {
                    try groups.items[gi].clauses.append(e.arena, .{ .params = params, .body = m[2..] });
                } else {
                    var clauses: std.ArrayList(MethodClause) = .empty;
                    try clauses.append(e.arena, .{ .params = params, .body = m[2..] });
                    try groups.append(e.arena, .{ .name = mname, .clauses = clauses });
                }
            }
            try out.append(e.arena, .{ .proto = proto, .methods = groups.items });
        }
        return out.items;
    }

    /// Expand the method map `{:m1 (fn ...) ...}` for one protocol inside `deftype` or `reify`.
    fn expandProtoImplMap(e: *Expander, methods: []const MethodGroup, fields: ?[]const FieldSpec, escaped_local: ?*bool) Error!Form {
        const map_items = try e.arena.alloc(Form, methods.len * 2);
        for (methods, 0..) |group, gi| {
            map_items[gi * 2] = .{ .keyword = group.name };
            var fn_items: std.ArrayList(Form) = .empty;
            try fn_items.append(e.arena, .{ .symbol = "fn" });
            for (group.clauses.items) |cl| {
                const self_sym = try e.gensymName("self");
                const extra_count = cl.params.len - 1;
                const fn_params = try e.arena.alloc(Form, cl.params.len);
                fn_params[0] = .{ .symbol = self_sym };
                const arg_syms = try e.arena.alloc([]const u8, extra_count);
                for (0..extra_count) |k| {
                    arg_syms[k] = try e.gensymName("arg");
                    fn_params[1 + k] = .{ .symbol = arg_syms[k] };
                }

                // 1. Pre/post conditions on the method body.
                var inner_body = try e.wrapPrePost(cl.body);

                // 2. Inner let binding `this` (if not `_`) and non-this params (supports destructuring).
                var inner_binds: std.ArrayList(Form) = .empty;
                const this_pat = cl.params[0];
                if (!(this_pat == .symbol and eq(this_pat.symbol, "_"))) {
                    try inner_binds.append(e.arena, this_pat);
                    try inner_binds.append(e.arena, .{ .symbol = self_sym });
                }
                for (0..extra_count) |k| {
                    try inner_binds.append(e.arena, cl.params[1 + k]);
                    try inner_binds.append(e.arena, .{ .symbol = arg_syms[k] });
                }
                if (inner_binds.items.len > 0) {
                    const let_form = try e.arena.alloc(Form, 2 + inner_body.len);
                    let_form[0] = .{ .symbol = "let" };
                    let_form[1] = .{ .vector = inner_binds.items };
                    @memcpy(let_form[2..], inner_body);
                    inner_body = try e.arena.dupe(Form, &.{.{ .list = let_form }});
                }

                // 3. Loop over non-this params so `recur` in method bodies omits `this`.
                const loop_binds = try e.arena.alloc(Form, extra_count * 2);
                for (0..extra_count) |k| {
                    loop_binds[k * 2] = .{ .symbol = arg_syms[k] };
                    loop_binds[k * 2 + 1] = .{ .symbol = arg_syms[k] };
                }
                const loop_form = try e.arena.alloc(Form, 2 + inner_body.len);
                loop_form[0] = .{ .symbol = "loop" };
                loop_form[1] = .{ .vector = loop_binds };
                @memcpy(loop_form[2..], inner_body);
                var wrapped: Form = .{ .list = loop_form };

                // 4. For deftype, bind immutable fields outside the loop so params can shadow them.
                if (fields) |fs| {
                    var field_binds: std.ArrayList(Form) = .empty;
                    for (fs, 0..) |field, fidx| {
                        if (!field.mutable) {
                            try field_binds.append(e.arena, .{ .symbol = field.name });
                            try field_binds.append(e.arena, try e.call(core_prefix ++ "%field-get-idx", &.{
                                .{ .symbol = self_sym },
                                .{ .int = @intCast(fidx) },
                            }));
                        }
                    }
                    if (field_binds.items.len > 0) {
                        const field_let = try e.arena.alloc(Form, 3);
                        field_let[0] = .{ .symbol = "let" };
                        field_let[1] = .{ .vector = field_binds.items };
                        field_let[2] = wrapped;
                        wrapped = .{ .list = field_let };
                    }
                }

                // Expand the method body in the right lexical scope.
                const saved_locals = e.locals;
                const saved_scope = e.deftype_scope;
                defer {
                    e.deftype_scope = saved_scope;
                    e.locals = saved_locals;
                }
                var new_scope: DeftypeScope = undefined;
                if (fields) |fs| {
                    e.locals = .empty;
                    if (escaped_local) |flag| {
                        // Cached reify: preserve any enclosing deftype mutable fields while watching for uncaptured outer locals.
                        new_scope = .{
                            .self_sym = if (saved_scope) |sc| sc.self_sym else self_sym,
                            .fields = if (saved_scope) |sc| sc.fields else &.{},
                            .outer_locals = saved_locals.items,
                            .escaped_local = flag,
                            .parent = saved_scope,
                        };
                    } else {
                        new_scope = .{
                            .self_sym = self_sym,
                            .fields = fs,
                            .outer_locals = saved_locals.items,
                            .parent = saved_scope,
                        };
                    }
                    e.deftype_scope = &new_scope;
                }
                const saved_len = e.locals.items.len;
                defer if (fields == null) e.locals.shrinkRetainingCapacity(saved_len);

                const expanded_params = try e.arena.alloc(Form, cl.params.len);
                for (fn_params, expanded_params) |p, *dst| {
                    dst.* = .{ .symbol = try e.bindLocal(p.symbol) };
                }
                const expanded_body = try e.expand(wrapped);

                if (group.clauses.items.len == 1) {
                    try fn_items.append(e.arena, .{ .vector = expanded_params });
                    try fn_items.append(e.arena, expanded_body);
                } else {
                    const clause = try e.arena.alloc(Form, 2);
                    clause[0] = .{ .vector = expanded_params };
                    clause[1] = expanded_body;
                    try fn_items.append(e.arena, .{ .list = clause });
                }
            }
            map_items[gi * 2 + 1] = .{ .list = fn_items.items };
        }
        return .{ .map = map_items };
    }

    /// `deftype`, or `defrecord` when `record` is true. A record is a type with one more
    /// field after its own fields, `__extmap`, for the keys that are not fields (ADR 0024).
    fn deftypeForm(e: *Expander, args: []const Form, record: bool) Error!Form {
        if (args.len < 2 or args[0] != .symbol or args[1] != .vector) return error.BadForm;
        const type_short = stripCorePrefix(args[0].symbol);
        const raw_fields = args[1].vector;
        const form_name = if (record) "defrecord" else "deftype";
        if (raw_fields.len > (if (record) @as(usize, 61) else 62)) {
            e.diag("{s} supports at most {d} fields", .{ form_name, if (record) @as(usize, 61) else 62 });
            return error.BadForm;
        }
        var fields: std.ArrayList(FieldSpec) = .empty;
        var mut_mask: i64 = 0;
        for (raw_fields, 0..) |rf, idx| {
            var fname: []const u8 = undefined;
            var mutable = false;
            if (rf == .symbol) {
                fname = unqualified(rf.symbol);
            } else if (rf == .list and rf.list.len == 2 and rf.list[0] == .symbol and eq(rf.list[0].symbol, "%mutable") and rf.list[1] == .symbol) {
                fname = unqualified(rf.list[1].symbol);
                mutable = true;
                mut_mask |= (@as(i64, 1) << @intCast(idx));
            } else {
                e.diag("{s} field must be a symbol", .{form_name});
                return error.BadForm;
            }
            for (fields.items) |prev| {
                if (eq(prev.name, fname)) {
                    e.diag("duplicate {s} field {s}", .{ form_name, fname });
                    return error.BadForm;
                }
            }
            try fields.append(e.arena, .{ .name = fname, .mutable = mutable });
        }
        const own_fields = fields.items.len;
        if (record) try fields.append(e.arena, .{ .name = "__extmap", .mutable = false });

        // Skip optional keyword/value options (e.g. :load-ns true).
        var rest = args[2..];
        while (rest.len >= 2 and rest[0] == .keyword) rest = rest[2..];

        const specs = try e.parseProtoSpecs(rest);

        // Register type and factory before expanding method bodies so they are in scope.
        const type_name = try e.define(type_short, false);
        const ctor_short = try std.fmt.allocPrint(e.arena, "->{s}", .{type_short});
        const ctor_name = try e.define(ctor_short, false);
        if (record) try e.records.put(e.arena, type_name, own_fields);

        var do_items: std.ArrayList(Form) = .empty;
        try do_items.append(e.arena, .{ .symbol = "do" });

        // (def <Type> (%make-type "<Type>" [:f0 :f1 ...] <mut_mask>))
        const field_kws = try e.arena.alloc(Form, fields.items.len);
        for (fields.items, field_kws) |f, *dst| dst.* = .{ .keyword = f.name };
        const make_type = try e.call(core_prefix ++ "%make-type", &.{
            .{ .string = type_name },
            .{ .vector = field_kws },
            .{ .int = mut_mask },
        });
        try do_items.append(e.arena, try e.call("def", &.{ .{ .symbol = type_name }, make_type }));

        // (defn ->Type [f0 f1 ...] (%new-instance <Type> f0 f1 ...))
        const ctor_params = try e.arena.alloc(Form, own_fields);
        const new_args = try e.arena.alloc(Form, 1 + fields.items.len);
        new_args[0] = .{ .symbol = type_name };
        if (record) new_args[new_args.len - 1] = .nil;
        for (0..own_fields) |idx| {
            const pname = try std.fmt.allocPrint(e.arena, "f__{d}", .{idx});
            ctor_params[idx] = .{ .symbol = pname };
            new_args[1 + idx] = .{ .symbol = pname };
        }
        const ctor_body = try e.call(core_prefix ++ "%new-instance", new_args);
        const ctor_def = try e.arena.alloc(Form, 4);
        ctor_def[0] = .{ .symbol = "defn" };
        ctor_def[1] = .{ .symbol = ctor_name };
        ctor_def[2] = .{ .vector = ctor_params };
        ctor_def[3] = ctor_body;
        try do_items.append(e.arena, .{ .list = ctor_def });

        // (extend <Type> <Proto> {:m1 (fn ...) ...}) for each protocol spec
        for (specs) |spec| {
            const proto_expr = try e.expand(spec.proto);
            const impl_map = try e.expandProtoImplMap(spec.methods, fields.items[0..own_fields], null);
            try do_items.append(e.arena, try e.call(core_prefix ++ "extend", &.{
                .{ .symbol = type_name },
                proto_expr,
                impl_map,
            }));
        }

        if (record) {
            // (defn map->Type [m] (%map->record <Type> [:f0 ...] m))
            const factory_short = try std.fmt.allocPrint(e.arena, "map->{s}", .{type_short});
            const factory_name = try e.define(factory_short, false);
            const factory_def = try e.arena.alloc(Form, 4);
            factory_def[0] = .{ .symbol = "defn" };
            factory_def[1] = .{ .symbol = factory_name };
            factory_def[2] = .{ .vector = try e.arena.dupe(Form, &.{.{ .symbol = "m__0" }}) };
            factory_def[3] = try e.call(core_prefix ++ "%map->record", &.{ .{ .symbol = type_name }, .{ .vector = field_kws[0..own_fields] }, .{ .symbol = "m__0" } });
            try do_items.append(e.arena, .{ .list = factory_def });

            // (%record-extend! <Type> [:f0 :f1 ...]) gives the map methods that the specs did not.
            try do_items.append(e.arena, try e.call(core_prefix ++ "%record-extend!", &.{ .{ .symbol = type_name }, .{ .vector = field_kws[0..own_fields] } }));
        }

        // Return the type descriptor, matching Clojure.
        try do_items.append(e.arena, .{ .symbol = type_name });
        return .{ .list = do_items.items };
    }

    fn collectFormSymbols(arena: Allocator, form: Form, set: *std.StringHashMapUnmanaged(void)) Error!void {
        switch (form) {
            .symbol => |s| try set.put(arena, s, {}),
            .list, .vector, .map, .set => |items| for (items) |x| try collectFormSymbols(arena, x, set),
            else => {},
        }
    }

    fn reifyForm(e: *Expander, args: []const Form) Error!Form {
        const specs = try e.parseProtoSpecs(args);

        // Cache one type descriptor per reify form when protocols are non-local and not inside defmacro.
        var can_cache = !e.in_defmacro;
        if (can_cache) {
            for (specs) |spec| {
                if (spec.proto != .symbol or e.isLocal(spec.proto.symbol)) {
                    can_cache = false;
                    break;
                }
            }
        }

        var used: std.StringHashMapUnmanaged(void) = .empty;
        if (can_cache) {
            for (specs) |spec| {
                for (spec.methods) |g| {
                    for (g.clauses.items) |cl| {
                        for (cl.body) |b| try collectFormSymbols(e.arena, b, &used);
                    }
                }
            }
            if (e.deftype_scope) |scope| try used.put(e.arena, scope.self_sym, {});
        }

        var captured: std.ArrayList(Local) = .empty;
        var cap_fields: std.ArrayList(FieldSpec) = .empty;
        if (can_cache and e.locals.items.len > 0) {
            // Walk from innermost to outermost so each source name captures its innermost binding.
            var seen: std.StringHashMapUnmanaged(void) = .empty;
            var i = e.locals.items.len;
            while (i > 0) {
                i -= 1;
                const loc = e.locals.items[i];
                if (seen.contains(loc.name)) continue;
                try seen.put(e.arena, loc.name, {});
                if (used.contains(loc.name)) {
                    try captured.append(e.arena, loc);
                    try cap_fields.append(e.arena, .{ .name = loc.name, .mutable = false });
                }
            }
            if (captured.items.len > 62) can_cache = false;
        }

        if (can_cache) {
            var escaped = false;
            const map_items = try e.arena.alloc(Form, specs.len * 2);
            for (specs, 0..) |spec, idx| {
                map_items[idx * 2] = try e.expand(spec.proto);
                map_items[idx * 2 + 1] = try e.expandProtoImplMap(spec.methods, cap_fields.items, &escaped);
            }
            if (!escaped) {
                // Hoist a private atom holding the one type descriptor for this reify site.
                e.current.reify_sites += 1;
                const cache_short = try std.fmt.allocPrint(e.arena, "%reify-type__{d}", .{e.current.reify_sites});
                const cache_name = try e.define(cache_short, true);
                const atom_nil = try e.call(core_prefix ++ "atom", &.{.nil});
                try e.emitOut(try e.call("def-", &.{ .{ .symbol = cache_name }, atom_nil }));

                const field_kws = try e.arena.alloc(Form, cap_fields.items.len);
                for (0..cap_fields.items.len) |idx| {
                    field_kws[idx] = .{ .keyword = try std.fmt.allocPrint(e.arena, "%cap{d}", .{idx}) };
                }

                const t_sym = try e.gensymName("reify_t");
                const init_call = try e.call(core_prefix ++ "%init-reify-type", &.{
                    .{ .symbol = cache_name },
                    .{ .vector = field_kws },
                    .{ .map = map_items },
                });
                const type_expr = try e.call("if", &.{ .{ .symbol = t_sym }, .{ .symbol = t_sym }, init_call });
                const inst_args = try e.arena.alloc(Form, 1 + captured.items.len);
                inst_args[0] = type_expr;
                for (captured.items, 0..) |loc, idx| inst_args[1 + idx] = .{ .symbol = loc.renamed };
                const new_call = try e.call(core_prefix ++ "%new-instance", inst_args);
                const bindings = try e.arena.alloc(Form, 2);
                bindings[0] = .{ .symbol = t_sym };
                bindings[1] = try e.call(core_prefix ++ "deref", &.{.{ .symbol = cache_name }});
                return e.callWithBindings("let", bindings, &.{new_call});
            }
        }

        const map_items = try e.arena.alloc(Form, specs.len * 2);
        for (specs, 0..) |spec, idx| {
            map_items[idx * 2] = try e.expand(spec.proto);
            map_items[idx * 2 + 1] = try e.expandProtoImplMap(spec.methods, null, null);
        }
        return e.call(core_prefix ++ "%new-reify", &.{.{ .map = map_items }});
    }

    fn isCatchClass(f: Form) bool {
        return switch (f) {
            .keyword => true,
            .symbol => |s| s.len > 0 and (std.ascii.isUpper(s[0]) or std.mem.indexOfAny(u8, s, "./") != null),
            else => false,
        };
    }

    fn tryForm(e: *Expander, args: []const Form) Error!Form {
        const out = try e.arena.alloc(Form, args.len + 1);
        out[0] = .{ .symbol = "try" };
        for (args, 0..) |a, i| {
            if (a == .list and isCall(a.list, "catch")) {
                // Support both clozy's (catch e body...) and Clojure's (catch Exception e body...).
                const var_idx: usize = if (a.list.len >= 4 and a.list[2] == .symbol and isCatchClass(a.list[1])) 2 else 1;
                if (a.list.len <= var_idx or a.list[var_idx] != .symbol) return error.BadForm;
                const saved = e.locals.items.len;
                defer e.locals.shrinkRetainingCapacity(saved);
                const bound = try e.bindLocal(a.list[var_idx].symbol);
                const body_slice = a.list[var_idx + 1 ..];
                const clause = try e.arena.alloc(Form, 2 + body_slice.len);
                clause[0] = a.list[0];
                clause[1] = .{ .symbol = bound };
                for (body_slice, 0..) |x, k| clause[2 + k] = try e.expand(x);
                out[i + 1] = .{ .list = clause };
            } else if (a == .list and isCall(a.list, "finally")) {
                const clause = try e.arena.alloc(Form, a.list.len);
                clause[0] = a.list[0];
                for (a.list[1..], 1..) |x, k| clause[k] = try e.expand(x);
                out[i + 1] = .{ .list = clause };
            } else {
                out[i + 1] = try e.expand(a);
            }
        }
        return .{ .list = out };
    }

    // Macros

    fn defmacroForm(e: *Expander, args: []const Form) Error!Form {
        if (args.len < 2 or args[0] != .symbol) return error.BadForm;
        const name = try e.define(args[0].symbol, false);
        // As in Clojure, the body sees the form of the call as &form and the locals
        // where it is used as &env: (fn [&form &env & args] (apply (fn ...) args)).
        const inner = try e.arena.alloc(Form, args.len);
        inner[0] = .{ .symbol = "fn" };
        @memcpy(inner[1..], args[1..]);
        const wrapper = [_]Form{
            .{ .vector = &.{ .{ .symbol = "&form" }, .{ .symbol = "&env" }, .{ .symbol = "&" }, .{ .symbol = "%macro-args" } } },
            .{ .list = &.{ .{ .symbol = "clojure.core/apply" }, .{ .list = inner }, .{ .symbol = "%macro-args" } } },
        };
        const saved_macro = e.in_defmacro;
        e.in_defmacro = true;
        defer e.in_defmacro = saved_macro;
        const function = try e.fnForm(&wrapper);
        try e.runner.addMacro(name, function);
        try e.macros.put(e.arena, name, {});
        return .nil;
    }

    /// &env of a macro: a map from the name of each local to nil.
    fn macroEnv(e: *Expander) Error!Form {
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var items: std.ArrayList(Form) = .empty;
        for (e.locals.items) |local| {
            if ((try seen.getOrPut(e.arena, local.name)).found_existing) continue;
            try items.appendSlice(e.arena, &.{ .{ .symbol = local.name }, .nil });
        }
        return .{ .map = items.items };
    }

    /// `whole` is the call: the name of the macro, then its arguments.
    fn useMacro(e: *Expander, name: []const u8, whole: []const Form) Error!Form {
        const args = whole[1..];
        if (e.expansion_depth >= max_expansion_depth) return error.ExpansionTooDeep;
        e.expansion_depth += 1;
        defer e.expansion_depth -= 1;
        // The runner needs the functions that are defined so far. While the core library loads,
        // `out` grows, so the runner takes a new copy when it has grown. The runner compiles
        // only the forms that are new since the last use.
        if (!e.core_done and e.runner.core.len < e.out.items.len) e.runner.core = try e.arena.dupe(Form, e.out.items);
        if (e.core_done) try e.syncProgram();
        const with_env = try e.arena.alloc(Form, whole.len + 1);
        with_env[0] = .{ .list = whole };
        with_env[1] = try e.macroEnv();
        @memcpy(with_env[2..], args);
        const result = e.runner.expand(e.arena, name, with_env) catch |err| {
            if (err == error.MacroFailed) e.diag("macro {s} failed: {s}", .{ name, e.runner.message });
            return err;
        };
        // Rename the symbols that the macro made with `name#`, except the ones that came in as arguments.
        var protected: std.StringHashMapUnmanaged(void) = .empty;
        for (args) |f| try collectAuto(e.arena, f, &protected);
        var fresh: std.StringHashMapUnmanaged([]const u8) = .empty;
        const form = try e.freshenForm(result, &protected, &fresh);
        return e.expand(form);
    }

    fn collectAuto(arena: Allocator, f: Form, set: *std.StringHashMapUnmanaged(void)) Error!void {
        switch (f) {
            .symbol => |s| if (std.mem.endsWith(u8, s, auto_suffix)) try set.put(arena, s, {}),
            .list, .vector, .map, .set => |items| for (items) |x| try collectAuto(arena, x, set),
            else => {},
        }
    }

    fn freshenForm(e: *Expander, f: Form, protected: *const std.StringHashMapUnmanaged(void), fresh: *std.StringHashMapUnmanaged([]const u8)) Error!Form {
        switch (f) {
            .symbol => |name| {
                if (!std.mem.endsWith(u8, name, auto_suffix) or protected.contains(name)) return f;
                if (fresh.get(name)) |n| return .{ .symbol = n };
                const trimmed = name[0 .. name.len - auto_suffix.len];
                const sep = std.mem.lastIndexOf(u8, trimmed, "__") orelse return f;
                e.gensym_counter += 1;
                const renamed = try std.fmt.allocPrint(e.arena, "{s}__{d}" ++ auto_suffix, .{ trimmed[0..sep], e.gensym_counter });
                try fresh.put(e.arena, name, renamed);
                return .{ .symbol = renamed };
            },
            .list => |items| return .{ .list = try e.freshenItems(items, protected, fresh) },
            .vector => |items| return .{ .vector = try e.freshenItems(items, protected, fresh) },
            .map => |items| return .{ .map = try e.freshenItems(items, protected, fresh) },
            .set => |items| return .{ .set = try e.freshenItems(items, protected, fresh) },
            else => return f,
        }
    }

    fn freshenItems(e: *Expander, items: []const Form, protected: *const std.StringHashMapUnmanaged(void), fresh: *std.StringHashMapUnmanaged([]const u8)) Error![]const Form {
        const out = try e.arena.alloc(Form, items.len);
        for (items, out) |x, *o| o.* = try e.freshenForm(x, protected, fresh);
        return out;
    }

    // Syntax-quote

    const Gensyms = struct { names: std.StringHashMapUnmanaged([]const u8) = .empty };

    fn autoSymbol(e: *Expander, gs: *Gensyms, name: []const u8) Error![]const u8 {
        if (name.len < 2 or name[name.len - 1] != '#') return name;
        if (gs.names.get(name)) |n| return n;
        e.gensym_counter += 1;
        const fresh = try std.fmt.allocPrint(e.arena, "{s}__{d}" ++ auto_suffix, .{ name[0 .. name.len - 1], e.gensym_counter });
        try gs.names.put(e.arena, name, fresh);
        return fresh;
    }

    fn isSplice(f: Form) bool {
        return f == .list and isCall(f.list, "unquote-splicing");
    }

    /// The code that builds the form `f` as data, already expanded: the code that
    /// it writes is final, and the forms of `~x` and `~@x` are expanded here. The
    /// code must not go through `expand` again, because `expand` would take the
    /// name of a function that it wrote for the name of a local of the program.
    /// `~x` is code, `~@x` is code for a sequence that is joined in, and `name#`
    /// is a new name.
    fn syntaxQuote(e: *Expander, f: Form, gs: *Gensyms) Error!Form {
        switch (f) {
            .nil, .bool, .int, .float, .string, .keyword => return f,
            .symbol => |name| {
                const sym = try e.qualifyForQuote(try e.autoSymbol(gs, name));
                return e.call("quote", &.{.{ .symbol = sym }});
            },
            .list => |items| {
                if (isCall(items, "unquote")) {
                    if (items.len != 2) return error.BadForm;
                    return e.expand(items[1]);
                }
                if (isCall(items, "unquote-splicing")) return error.BadForm;
                if (isCall(items, "syntax-quote")) return error.Unsupported;
                if (items.len == 0) return e.call("quote", &.{.{ .list = &.{} }});
                return e.syntaxSeq(core_prefix ++ "%list", core_prefix ++ "seq", items, gs);
            },
            .vector => |items| return e.syntaxSeq(core_prefix ++ "%vector", core_prefix ++ "vec", items, gs),
            .set => |items| return e.syntaxSeq(core_prefix ++ "%hash-set", core_prefix ++ "set", items, gs),
            .map => |items| {
                const out = try e.arena.alloc(Form, items.len);
                for (items, out) |x, *o| {
                    if (isSplice(x)) return error.Unsupported;
                    o.* = try e.syntaxQuote(x, gs);
                }
                return .{ .map = out };
            },
        }
    }

    /// The elements of a list or a vector. Without a splice, the collection is
    /// made from the elements. With splices, each run of elements and each
    /// spliced value is a piece, and `join` makes the collection of all pieces.
    fn syntaxSeq(e: *Expander, make: []const u8, convert: []const u8, items: []const Form, gs: *Gensyms) Error!Form {
        var has_splice = false;
        for (items) |item| if (isSplice(item)) {
            has_splice = true;
        };
        if (!has_splice) {
            const codes = try e.arena.alloc(Form, items.len);
            for (items, codes) |x, *c| c.* = try e.syntaxQuote(x, gs);
            if (eq(make, core_prefix ++ "%vector")) return .{ .vector = codes };
            if (eq(make, core_prefix ++ "%hash-set")) return .{ .set = codes };
            return e.call(make, codes);
        }
        var pieces: std.ArrayList(Form) = .empty;
        var run: std.ArrayList(Form) = .empty;
        for (items) |item| {
            if (isSplice(item)) {
                if (item.list.len != 2) return error.BadForm;
                if (run.items.len > 0) {
                    try pieces.append(e.arena, try e.call(core_prefix ++ "%vector", run.items));
                    run = .empty;
                }
                try pieces.append(e.arena, try e.expand(item.list[1]));
            } else {
                try run.append(e.arena, try e.syntaxQuote(item, gs));
            }
        }
        if (run.items.len > 0) try pieces.append(e.arena, try e.call(core_prefix ++ "%vector", run.items));
        const joined = try e.call(core_prefix ++ "concat", pieces.items);
        // seq would turn an empty list into nil.
        if (eq(make, core_prefix ++ "%list")) return e.call(core_prefix ++ "apply", &.{ .{ .symbol = make }, joined });
        return e.call(convert, &.{joined});
    }
};

test "a macro of the core library sees the functions defined before its use" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var r = ct.Runner.init(std.testing.allocator, &.{});
    defer r.deinit();
    const e = try Expander.init(arena, &r);
    // f is defined after the first macro use, and m2 calls it.
    try e.expandCore(
        \\(defn g [x] x)
        \\(defmacro m1 [x] x)
        \\(m1 1)
        \\(defn f [x] x)
        \\(defmacro m2 [x] (f x))
        \\(m2 42)
    );
    try std.testing.expect(e.core_done);
}

test "the core snapshot is the core library, expanded" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const gpa = std.testing.allocator;
    const src = @embedFile("core.clj");

    var r1 = ct.Runner.init(gpa, &.{});
    defer r1.deinit();
    const fresh = try Expander.init(arena, &r1);
    try fresh.expandCore(src);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try fresh.writeCore(gpa, &bytes);
    try std.testing.expectEqualSlices(u8, bytes.items, core_snapshot);

    // The compiled core library and macros: what the runner loads before a macro.
    const code = try ct.compileCore(gpa, arena, r1.core, r1.defs.items);
    try std.testing.expectEqualSlices(u8, code, core_code);

    // Loading it gives the same state, and its pre-compiled macros expand the same.
    var r2 = ct.Runner.init(gpa, &.{});
    defer r2.deinit();
    const loaded = try Expander.init(arena, &r2);
    try loaded.loadCore(src, bytes.items, code);
    try std.testing.expectEqual(fresh.gensym_counter, loaded.gensym_counter);
    try std.testing.expect(loaded.core_done);
    try std.testing.expectEqual(@as(usize, 0), loaded.out.items.len);
    try std.testing.expectEqual(fresh.out.items.len, loaded.core_entries.len);
    for (fresh.out.items, loaded.core_entries, fresh.out_at.items) |a, ce, at_a| {
        const b = try decodeCoreEntry(arena, ce);
        try expectSameForm(gpa, a, b);
        try std.testing.expectEqual(at_a == null, ce.pos == 0);
        if (at_a) |x| try std.testing.expectEqual(x.pos, ce.pos - 1);
        try std.testing.expectEqual(definedName(a) != null, ce.is_def);
        try std.testing.expectEqualStrings(removableName(a) orelse "", ce.removable);
    }
    try std.testing.expectEqual(fresh.macros.count(), loaded.macros.count());
    var mit = fresh.macros.keyIterator();
    while (mit.next()) |k| try std.testing.expect(loaded.macros.contains(k.*));
    try std.testing.expectEqual(fresh.globals.count(), loaded.globals.count());
    var git = fresh.globals.keyIterator();
    while (git.next()) |k| try std.testing.expect(loaded.globals.contains(k.*));

    // A pre-compiled core macro expands without compiling it, and a redefinition overrides it.
    const sample = try reader.readAll(arena, "(when true 42)");
    try expectSameForm(gpa, try fresh.expand(sample[0]), try loaded.expand(sample[0]));
    _ = try loaded.program("(defmacro when [t x] x) (when false 99)", "test.clj", &.{});
    try expectSameForm(gpa, .{ .int = 99 }, loaded.out.items[loaded.out.items.len - 1]);
}

fn expectSameForm(gpa: Allocator, a: Form, b: Form) !void {
    var x: std.ArrayList(u8) = .empty;
    defer x.deinit(gpa);
    var y: std.ArrayList(u8) = .empty;
    defer y.deinit(gpa);
    try codec.encode(gpa, &x, a);
    try codec.encode(gpa, &y, b);
    try std.testing.expectEqualSlices(u8, x.items, y.items);
}
