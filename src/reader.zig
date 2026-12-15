//! Reader: source text to forms. Supports nil, booleans, integers, strings,
//! symbols, keywords, lists, vectors and maps. The marks ' ` ~ and ~@ read as
//! (quote x), (syntax-quote x), (unquote x) and (unquote-splicing x). The mark @
//! reads as (deref x). #_ drops the next form. #(f % %2 %&) reads as
//! (fn [%1 %2 & %&] (f %1 %2 %&)). A character such as \a, \newline or
//! \u00e9 reads as a string of one character, because there is no character
//! type.
//!
//! ^meta drops the meta data and keeps the form. #'x reads as (var x), and
//! #"re" as (re-pattern "re") with the text of the regular expression as it
//! is. #inst and #uuid read as (%unsupported "#inst"), which fails when it
//! runs. Other tagged values are an error.
//!
//! Reader conditionals #?(...) and #?@(...) take the first branch for :clozy
//! or :default. The reader reads the other branches too, so they must hold
//! forms that it can read. As in Clojure, a tagged value there is read
//! without a meaning and dropped.
const std = @import("std");
const number = @import("rt/number.zig");
const char = @import("rt/char.zig");

pub const Form = union(enum) {
    nil,
    bool: bool,
    int: i64,
    float: f64,
    string: []const u8,
    symbol: []const u8,
    keyword: []const u8,
    list: []const Form,
    vector: []const Form,
    /// Keys and values alternate.
    map: []const Form,
    set: []const Form,
};

pub const ReadError = error{
    UnexpectedEof,
    UnexpectedCloser,
    BadNumber,
    BadEscape,
    OddMap,
    BadReaderConditional,
    NestedFnLiteral,
    BadCharacter,
    Unsupported,
    OutOfMemory,
};

/// Read all top-level forms. All memory comes from `arena`.
pub fn readAll(arena: std.mem.Allocator, src: []const u8) ReadError![]const Form {
    var err_pos: usize = 0;
    return (try readTop(arena, src, &err_pos, null)).forms;
}

/// The top-level forms of a source, and the offset in the source where each one starts.
pub const Top = struct {
    forms: []const Form,
    starts: []const usize,
};

/// Where a list, a vector or a map starts in the source. `items` is the address of its items.
pub const Span = struct { items: usize, pos: usize };

/// Read all top-level forms and their offsets. On an error, `err_pos` is the
/// offset of the problem. For a form that does not end, it is where the
/// top-level form starts.
/// When `spans` is given, it gets the span of each list, vector and map that is not empty.
pub fn readTop(arena: std.mem.Allocator, src: []const u8, err_pos: *usize, spans: ?*std.ArrayList(Span)) ReadError!Top {
    var r: Parser = .{ .arena = arena, .src = src, .spans = spans };
    var forms: std.ArrayList(Form) = .empty;
    var starts: std.ArrayList(usize) = .empty;
    while (true) {
        r.skipSpace();
        if (r.pos >= src.len) break;
        const start = r.pos;
        const it = r.item() catch |err| {
            err_pos.* = if (err == error.UnexpectedEof) start else r.pos;
            return err;
        };
        switch (it) {
            .none => {},
            .one => |f| {
                try forms.append(arena, f);
                try starts.append(arena, start);
            },
            .splice => {
                // Clojure does not let #?@ splice at the top level either.
                err_pos.* = start;
                return error.BadReaderConditional;
            },
        }
    }
    return .{ .forms = forms.items, .starts = starts.items };
}

/// The line and the column of offset `pos` in `src`. Both start at 1.
pub fn lineCol(src: []const u8, pos: usize) struct { line: usize, col: usize } {
    const end = @min(pos, src.len);
    const line = 1 + std.mem.count(u8, src[0..end], "\n");
    const line_start = if (std.mem.lastIndexOfScalar(u8, src[0..end], '\n')) |nl| nl + 1 else 0;
    return .{ .line = line, .col = 1 + end - line_start };
}

/// A place in a source file, formatted lazily to "file:line:col" only on errors.
pub const Location = struct {
    file: []const u8,
    src: []const u8,
    pos: usize,

    pub fn displayFile(self: Location, cwd: []const u8) []const u8 {
        if (cwd.len > 0 and self.file.len > cwd.len + 1 and std.mem.startsWith(u8, self.file, cwd) and self.file[cwd.len] == '/') {
            return self.file[cwd.len + 1 ..];
        }
        return self.file;
    }
};

/// What a reader conditional gives: no form, one form, or the forms that #?@ splices.
const Item = union(enum) {
    none,
    one: Form,
    splice: []const Form,
};

/// The features of clozy. :default matches in every dialect.
fn isFeature(name: []const u8) bool {
    return std.mem.eql(u8, name, "clozy") or std.mem.eql(u8, name, "default");
}

/// The end of a symbol, a keyword, a number or a character. Like Clojure, \
/// ends a token, so a\b is a and \b.
fn isDelimiter(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\r', '\n', ',', '(', ')', '[', ']', '{', '}', '"', ';', '\\' => true,
        else => false,
    };
}

/// The parameters that a #(...) uses.
const FnLiteral = struct {
    max_arg: u8 = 0,
    rest: bool = false,
};

/// Clojure allows 20 parameters in a #(...).
const max_fn_literal_args = 20;

const Parser = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    pos: usize = 0,
    spans: ?*std.ArrayList(Span) = null,
    fn_literal: ?*FnLiteral = null,
    /// More than 0 in a branch of a reader conditional that is not taken.
    suppress: u32 = 0,
    /// More than 0 inside `'...` or `(quote ...)`.
    quote_depth: u32 = 0,
    /// True only while reading the direct elements of a `deftype` field vector.
    in_deftype_fields: bool = false,

    fn skipSpace(p: *Parser) void {
        while (p.pos < p.src.len) {
            switch (p.src[p.pos]) {
                ' ', '\t', '\r', '\n', ',' => p.pos += 1,
                ';' => while (p.pos < p.src.len and p.src[p.pos] != '\n') : (p.pos += 1) {},
                else => return,
            }
        }
    }

    /// Read the next form where one form must be. A reader conditional that
    /// selects nothing is skipped.
    fn form(p: *Parser) ReadError!Form {
        while (true) {
            switch (try p.item()) {
                .none => {},
                .one => |f| return f,
                .splice => return error.BadReaderConditional,
            }
        }
    }

    /// Read the next form, or the result of a reader conditional.
    fn item(p: *Parser) ReadError!Item {
        p.skipSpace();
        if (p.pos + 1 < p.src.len and p.src[p.pos] == '#') {
            switch (p.src[p.pos + 1]) {
                '?' => return p.conditional(),
                '_' => {
                    p.pos += 2;
                    _ = try p.form();
                    return .none;
                },
                else => {},
            }
        }
        return .{ .one = try p.plain() };
    }

    /// #(...) at the #.
    fn fnLiteral(p: *Parser) ReadError!Form {
        if (p.fn_literal != null) return error.NestedFnLiteral;
        const start = p.pos;
        var lit: FnLiteral = .{};
        p.fn_literal = &lit;
        defer p.fn_literal = null;
        p.pos += 1;
        const body = try p.seq(')');
        const params = try p.arena.alloc(Form, lit.max_arg + @as(usize, if (lit.rest) 2 else 0));
        for (0..lit.max_arg) |i| params[i] = .{ .symbol = try std.fmt.allocPrint(p.arena, "%{d}", .{i + 1}) };
        if (lit.rest) {
            params[lit.max_arg] = .{ .symbol = "&" };
            params[lit.max_arg + 1] = .{ .symbol = "%&" };
        }
        const items = try p.arena.alloc(Form, 3);
        items[0] = .{ .symbol = "fn" };
        items[1] = .{ .vector = params };
        items[2] = .{ .list = body };
        if (p.spans) |spans| try spans.append(p.arena, .{ .items = @intFromPtr(items.ptr), .pos = start });
        return .{ .list = items };
    }

    /// A parameter of the #(...) that is being read: % is %1. Null for another symbol.
    fn fnLiteralArg(p: *Parser, tok: []const u8) ?Form {
        const lit = p.fn_literal orelse return null;
        if (tok[0] != '%') return null;
        if (tok.len == 1) {
            lit.max_arg = @max(lit.max_arg, 1);
            return .{ .symbol = "%1" };
        }
        if (std.mem.eql(u8, tok, "%&")) {
            lit.rest = true;
            return .{ .symbol = tok };
        }
        if (tok[1] == '0') return null;
        const n = std.fmt.parseUnsigned(u8, tok[1..], 10) catch return null;
        if (n > max_fn_literal_args) return null;
        lit.max_arg = @max(lit.max_arg, n);
        return .{ .symbol = tok };
    }

    /// #?(feature form ...) and #?@(feature [forms] ...)
    fn conditional(p: *Parser) ReadError!Item {
        p.pos += 2;
        const splicing = p.pos < p.src.len and p.src[p.pos] == '@';
        if (splicing) p.pos += 1;
        if (p.pos >= p.src.len) return error.UnexpectedEof;
        if (p.src[p.pos] != '(') return error.BadReaderConditional;
        p.pos += 1;
        var chosen: ?Form = null;
        while (true) {
            p.skipSpace();
            if (p.pos >= p.src.len) return error.UnexpectedEof;
            if (p.src[p.pos] == ')') {
                p.pos += 1;
                break;
            }
            if (chosen != null) {
                // Like Clojure, drop what comes after the branch that matches, without a check.
                _ = try p.suppressed();
                continue;
            }
            const feature = try p.form();
            if (feature != .keyword) return error.BadReaderConditional;
            p.skipSpace();
            if (p.pos < p.src.len and p.src[p.pos] == ')') return error.BadReaderConditional;
            if (isFeature(feature.keyword)) chosen = try p.form() else _ = try p.suppressed();
        }
        const c = chosen orelse return .none;
        if (!splicing) return .{ .one = c };
        return switch (c) {
            .list => |items| .{ .splice = items },
            .vector => |items| .{ .splice = items },
            else => error.BadReaderConditional,
        };
    }

    /// A form of a branch that is not taken.
    fn suppressed(p: *Parser) ReadError!Form {
        p.suppress += 1;
        defer p.suppress -= 1;
        return p.form();
    }

    /// (name arg), as a form.
    fn call1(p: *Parser, name: []const u8, arg: Form) ReadError!Form {
        const items = try p.arena.alloc(Form, 2);
        items[0] = .{ .symbol = name };
        items[1] = arg;
        return .{ .list = items };
    }

    /// #"re" at the #. A backslash keeps the next character, so \" does not end it.
    fn regex(p: *Parser) ReadError!Form {
        p.pos += 2;
        const start = p.pos;
        while (true) {
            if (p.pos >= p.src.len) return error.UnexpectedEof;
            switch (p.src[p.pos]) {
                '"' => break,
                '\\' => p.pos += 2,
                else => p.pos += 1,
            }
        }
        const text = try p.arena.dupe(u8, p.src[start..p.pos]);
        p.pos += 1;
        return p.call1("re-pattern", .{ .string = text });
    }

    /// #tag form at the #.
    fn tagged(p: *Parser) ReadError!Form {
        const start = p.pos;
        p.pos += 1;
        while (p.pos < p.src.len and !isDelimiter(p.src[p.pos])) p.pos += 1;
        const tag = p.src[start..p.pos];
        if (p.suppress > 0) {
            _ = try p.form();
            return .nil;
        }
        if (std.mem.eql(u8, tag, "#inst") or std.mem.eql(u8, tag, "#uuid")) {
            _ = try p.form();
            return p.call1("%unsupported", .{ .string = tag });
        }
        p.pos = start;
        return error.Unsupported;
    }

    fn plain(p: *Parser) ReadError!Form {
        if (p.pos >= p.src.len) return error.UnexpectedEof;
        switch (p.src[p.pos]) {
            '(' => return .{ .list = try p.seq(')') },
            '[' => return .{ .vector = try p.seq(']') },
            '{' => {
                const items = try p.seq('}');
                if (items.len % 2 != 0) return error.OddMap;
                return .{ .map = items };
            },
            ')', ']', '}' => return error.UnexpectedCloser,
            '\'' => {
                p.quote_depth += 1;
                defer p.quote_depth -= 1;
                return p.wrap(1, "quote");
            },
            '`' => return p.wrap(1, "syntax-quote"),
            '~' => {
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '@') return p.wrap(2, "unquote-splicing");
                return p.wrap(1, "unquote");
            },
            '@' => return p.wrap(1, "deref"),
            '#' => {
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '(') return p.fnLiteral();
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '\'') return p.wrap(2, "var");
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '"') return p.regex();
                if (p.pos + 1 < p.src.len and std.ascii.isAlphabetic(p.src[p.pos + 1])) return p.tagged();
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '{') {
                    p.pos += 1;
                    return .{ .set = try p.seq('}') };
                }
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '#') {
                    // ##Inf, ##-Inf and ##NaN
                    p.pos += 2;
                    const start = p.pos;
                    while (p.pos < p.src.len and (std.ascii.isAlphanumeric(p.src[p.pos]) or p.src[p.pos] == '-')) p.pos += 1;
                    const name = p.src[start..p.pos];
                    if (std.mem.eql(u8, name, "Inf")) return .{ .float = std.math.inf(f64) };
                    if (std.mem.eql(u8, name, "-Inf")) return .{ .float = -std.math.inf(f64) };
                    if (std.mem.eql(u8, name, "NaN")) return .{ .float = std.math.nan(f64) };
                    return error.BadNumber;
                }
                return error.Unsupported;
            },
            '^' => {
                // Keep :volatile-mutable and :unsynchronized-mutable only in deftype field vectors; drop other metadata.
                p.pos += 1;
                const keep_mutable = p.in_deftype_fields;
                p.in_deftype_fields = false;
                const meta = try p.form();
                p.in_deftype_fields = keep_mutable;
                const target = try p.form();
                if (keep_mutable and target == .symbol and isMutableMeta(meta)) {
                    return p.call1("%mutable", target);
                }
                return target;
            },
            '"' => return p.string(),
            '\\' => return p.character(),
            else => return p.atom(),
        }
    }

    fn isMutableMeta(meta: Form) bool {
        return switch (meta) {
            .keyword => |k| std.mem.eql(u8, k, "volatile-mutable") or std.mem.eql(u8, k, "unsynchronized-mutable"),
            .map => |items| blk: {
                var i: usize = 0;
                while (i + 1 < items.len) : (i += 2) {
                    if (items[i] == .keyword and
                        (std.mem.eql(u8, items[i].keyword, "volatile-mutable") or
                            std.mem.eql(u8, items[i].keyword, "unsynchronized-mutable")) and
                        items[i + 1] != .nil and !(items[i + 1] == .bool and !items[i + 1].bool))
                    {
                        break :blk true;
                    }
                }
                break :blk false;
            },
            else => false,
        };
    }

    /// Skip `mark_len` characters, read one form, and return (name form).
    fn wrap(p: *Parser, mark_len: usize, name: []const u8) ReadError!Form {
        p.pos += mark_len;
        const inner = try p.form();
        const items = try p.arena.alloc(Form, 2);
        items[0] = .{ .symbol = name };
        items[1] = inner;
        return .{ .list = items };
    }

    fn seq(p: *Parser, closer: u8) ReadError![]const Form {
        const start = p.pos;
        p.pos += 1; // opener
        const saved_deftype = p.in_deftype_fields;
        // Only direct elements of a deftype field vector keep mutable metadata.
        p.in_deftype_fields = (closer == ']' and saved_deftype);
        defer p.in_deftype_fields = saved_deftype;
        var quoted = false;
        defer if (quoted) {
            p.quote_depth -= 1;
        };
        var items: std.ArrayList(Form) = .empty;
        while (true) {
            p.skipSpace();
            if (p.pos >= p.src.len) return error.UnexpectedEof;
            if (p.src[p.pos] == closer) {
                p.pos += 1;
                if (p.spans) |spans| if (items.items.len > 0) try spans.append(p.arena, .{ .items = @intFromPtr(items.items.ptr), .pos = start });
                return items.items;
            }
            if (closer == ')' and !quoted and items.items.len == 1 and items.items[0] == .symbol and std.mem.eql(u8, items.items[0].symbol, "quote")) {
                quoted = true;
                p.quote_depth += 1;
            }
            const deftype_fields = closer == ')' and p.quote_depth == 0 and items.items.len == 2 and
                items.items[0] == .symbol and
                (std.mem.eql(u8, items.items[0].symbol, "deftype") or std.mem.eql(u8, items.items[0].symbol, "clojure.core/deftype")) and
                p.src[p.pos] == '[';
            const prev_deftype = p.in_deftype_fields;
            if (deftype_fields) p.in_deftype_fields = true;
            defer p.in_deftype_fields = prev_deftype;
            switch (try p.item()) {
                .none => {},
                .one => |f| try items.append(p.arena, f),
                .splice => |forms| try items.appendSlice(p.arena, forms),
            }
        }
    }

    fn hex4(p: *Parser) ReadError!u21 {
        if (p.pos + 4 > p.src.len) return error.BadEscape;
        const n = std.fmt.parseInt(u16, p.src[p.pos..][0..4], 16) catch return error.BadEscape;
        p.pos += 4;
        return n;
    }

    fn string(p: *Parser) ReadError!Form {
        p.pos += 1; // opening quote
        var buf: std.ArrayList(u8) = .empty;
        while (p.pos < p.src.len) {
            const c = p.src[p.pos];
            p.pos += 1;
            switch (c) {
                '"' => return .{ .string = buf.items },
                '\\' => {
                    if (p.pos >= p.src.len) return error.UnexpectedEof;
                    const e = p.src[p.pos];
                    p.pos += 1;
                    if (e == 'u') {
                        // \uXXXX, and a pair of them for a character beyond the basic plane.
                        var cp = try p.hex4();
                        if (cp >= 0xD800 and cp < 0xDC00) {
                            if (p.pos + 2 > p.src.len or p.src[p.pos] != '\\' or p.src[p.pos + 1] != 'u') return error.BadEscape;
                            p.pos += 2;
                            const low = try p.hex4();
                            if (low < 0xDC00 or low > 0xDFFF) return error.BadEscape;
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
                        } else if (cp >= 0xDC00 and cp < 0xE000) {
                            return error.BadEscape;
                        }
                        var utf: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &utf) catch return error.BadEscape;
                        try buf.appendSlice(p.arena, utf[0..n]);
                        continue;
                    }
                    try buf.append(p.arena, switch (e) {
                        'n' => '\n',
                        't' => '\t',
                        'r' => '\r',
                        'b' => 8,
                        'f' => 12,
                        '"', '\\' => e,
                        else => return error.BadEscape,
                    });
                },
                else => try buf.append(p.arena, c),
            }
        }
        return error.UnexpectedEof;
    }

    /// \c at the backslash.
    fn character(p: *Parser) ReadError!Form {
        p.pos += 1;
        if (p.pos >= p.src.len) return error.UnexpectedEof;
        const len = char.tokenLen(p.src[p.pos..], isDelimiter);
        const cp = try char.parse(p.src[p.pos..][0..len]);
        p.pos += len;
        var utf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &utf) catch return error.BadCharacter;
        return .{ .string = try p.arena.dupe(u8, utf[0..n]) };
    }

    fn atom(p: *Parser) ReadError!Form {
        const start = p.pos;
        while (p.pos < p.src.len and !isDelimiter(p.src[p.pos])) p.pos += 1;
        const tok = p.src[start..p.pos];
        if (std.mem.eql(u8, tok, "nil")) return .nil;
        if (std.mem.eql(u8, tok, "true")) return .{ .bool = true };
        if (std.mem.eql(u8, tok, "false")) return .{ .bool = false };
        if (tok[0] == ':') return .{ .keyword = tok[1..] };
        const numeric = std.ascii.isDigit(tok[0]) or
            (tok.len > 1 and (tok[0] == '-' or tok[0] == '+') and std.ascii.isDigit(tok[1]));
        if (numeric) {
            return switch (try number.parse(tok)) {
                .int => |n| .{ .int = n },
                .float => |f| .{ .float = f },
            };
        }
        if (p.fnLiteralArg(tok)) |arg| return arg;
        return .{ .symbol = tok };
    }
};

test "quote marks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const forms = try readAll(arena.allocator(), "'a `(b ~c ~@d) ''e");
    try std.testing.expectEqual(3, forms.len);
    try std.testing.expectEqualStrings("quote", forms[0].list[0].symbol);
    try std.testing.expectEqualStrings("a", forms[0].list[1].symbol);
    const sq = forms[1].list;
    try std.testing.expectEqualStrings("syntax-quote", sq[0].symbol);
    try std.testing.expectEqualStrings("unquote", sq[1].list[1].list[0].symbol);
    try std.testing.expectEqualStrings("unquote-splicing", sq[1].list[2].list[0].symbol);
    try std.testing.expectEqualStrings("quote", forms[2].list[1].list[0].symbol);
    try std.testing.expectError(error.UnexpectedEof, readAll(arena.allocator(), "'"));
}

test "read" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const forms = try readAll(arena.allocator(), "(+ 1 -2) ; c\n[:a \"x\\n\" nil] {:a 1 :b [2]}");
    try std.testing.expectEqual(3, forms.len);
    try std.testing.expectEqual(4, forms[2].map.len);
    try std.testing.expectEqual(2, forms[2].map[3].vector[0].int);
    try std.testing.expectError(error.OddMap, readAll(arena.allocator(), "{:a}"));
    try std.testing.expectEqual(3, forms[0].list.len);
    try std.testing.expectEqual(-2, forms[0].list[2].int);
    try std.testing.expectEqualStrings("x\n", forms[1].vector[1].string);
}

test "positions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var err_pos: usize = 0;
    const src = "(a)\n  ; c\n  [b]\n";
    var spans: std.ArrayList(Span) = .empty;
    const top = try readTop(arena.allocator(), src, &err_pos, &spans);
    try std.testing.expectEqual(2, spans.items.len);
    try std.testing.expectEqual(top.starts[1], spans.items[1].pos);
    try std.testing.expectEqual(2, top.forms.len);
    const lc = lineCol(src, top.starts[1]);
    try std.testing.expectEqual(3, lc.line);
    try std.testing.expectEqual(3, lc.col);
    try std.testing.expectError(error.Unsupported, readTop(arena.allocator(), "(a)\n(b #x(c))", &err_pos, null));
    try std.testing.expectEqual(2, lineCol("(a)\n(b #x(c))", err_pos).line);
    try std.testing.expectError(error.UnexpectedEof, readTop(arena.allocator(), "(a)\n\n(b (c)", &err_pos, null));
    try std.testing.expectEqual(5, err_pos);
}

test "reader conditionals" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The first branch for :clozy or :default wins. Other branches are read but dropped.
    const forms = try readAll(a, "#?(:clj 1 :clozy 2 :default 3) #?(:cljs \"x\" :default 4) #?(:cljs 5) [0 #?@(:clj [9] :default [1 2]) #?(:lpy 6) 3]");
    try std.testing.expectEqual(3, forms.len);
    try std.testing.expectEqual(2, forms[0].int);
    try std.testing.expectEqual(4, forms[1].int);
    try std.testing.expectEqual(4, forms[2].vector.len);
    try std.testing.expectEqual(2, forms[2].vector[2].int);
    // A conditional that selects nothing after a quote mark gives way to the next form.
    const q = try readAll(a, "'#?(:cljs 1) x");
    try std.testing.expectEqual(1, q.len);
    try std.testing.expectEqualStrings("x", q[0].list[1].symbol);
    // In the ns form, as in the test suite.
    const ns = try readAll(a, "(ns a (:require #?(:cljs [cljs.test :as t] :default [clojure.test :as t])))");
    try std.testing.expectEqualStrings("clojure.test", ns[0].list[2].list[1].vector[0].symbol);
    try std.testing.expectError(error.BadReaderConditional, readAll(a, "#?@(:default [1])"));
    try std.testing.expectError(error.BadReaderConditional, readAll(a, "(#?@(:default 1))"));
    try std.testing.expectError(error.BadReaderConditional, readAll(a, "#?(:clj)"));
    try std.testing.expectError(error.BadReaderConditional, readAll(a, "#?(clj 1)"));
    try std.testing.expectError(error.BadReaderConditional, readAll(a, "#?(:clj 1 :cljs)"));
    // After the branch that matches, Clojure does not check the forms.
    const extra = try readAll(a, "#?(:clj 1 :default 2 3 x)");
    try std.testing.expectEqual(1, extra.len);
    try std.testing.expectEqual(2, extra[0].int);
    try std.testing.expectError(error.BadReaderConditional, readAll(a, "#?[:clj 1]"));
    try std.testing.expectError(error.UnexpectedEof, readAll(a, "#?(:clj 1"));
}

test "discard and function literals" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // #_ drops the next form, also a list, and #_ #_ drops two.
    const d = try readAll(a, "#_x 1 [2 #_(3 4) 5 #_ #_ 6 7] #_8");
    try std.testing.expectEqual(2, d.len);
    try std.testing.expectEqual(2, d[1].vector.len);
    try std.testing.expectEqual(5, d[1].vector[1].int);
    const f = try readAll(a, "#(+ % %3 %&) #(do 1) #(%20)");
    const params = f[0].list[1].vector;
    try std.testing.expectEqualStrings("fn", f[0].list[0].symbol);
    try std.testing.expectEqual(5, params.len);
    try std.testing.expectEqualStrings("%3", params[2].symbol);
    try std.testing.expectEqualStrings("&", params[3].symbol);
    try std.testing.expectEqualStrings("%&", params[4].symbol);
    try std.testing.expectEqualStrings("%1", f[0].list[2].list[1].symbol);
    try std.testing.expectEqual(0, f[1].list[1].vector.len);
    try std.testing.expectEqual(20, f[2].list[1].vector.len);
    // % outside of #() and %21 are plain symbols.
    try std.testing.expectEqualStrings("%", (try readAll(a, "%"))[0].symbol);
    try std.testing.expectEqual(0, (try readAll(a, "#(%21)"))[0].list[1].vector.len);
    try std.testing.expectError(error.NestedFnLiteral, readAll(a, "#(#(1))"));
    try std.testing.expectError(error.UnexpectedCloser, readAll(a, "(1 #_)"));
}

test "characters" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const forms = try readAll(a, "[\\a \\( \\) \\space \\u00e9 \\é \\\\ \\\" \\; \\, a\\b]");
    const want = [_][]const u8{ "a", "(", ")", " ", "é", "é", "\\", "\"", ";", ",", "a", "b" };
    try std.testing.expectEqual(want.len, forms[0].vector.len);
    for (want[0..10], 0..) |s, i| try std.testing.expectEqualStrings(s, forms[0].vector[i].string);
    // \ ends a symbol, as in Clojure.
    try std.testing.expectEqualStrings("a", forms[0].vector[10].symbol);
    try std.testing.expectEqualStrings("b", forms[0].vector[11].string);
    try std.testing.expectError(error.BadCharacter, readAll(a, "\\abc"));
    try std.testing.expectError(error.BadCharacter, readAll(a, "\\uD800"));
    try std.testing.expectError(error.UnexpectedEof, readAll(a, "\\"));
}

test "meta, var quote, regular expressions and tags" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const forms = try readAll(a, "^:const x ^{:doc \"d\"} ^long y #'z #\"a\\d\\\"b\" #inst \"2020\"");
    try std.testing.expectEqual(5, forms.len);
    try std.testing.expectEqualStrings("x", forms[0].symbol);
    try std.testing.expectEqualStrings("y", forms[1].symbol);
    try std.testing.expectEqualStrings("var", forms[2].list[0].symbol);
    try std.testing.expectEqualStrings("re-pattern", forms[3].list[0].symbol);
    try std.testing.expectEqualStrings("a\\d\\\"b", forms[3].list[1].string);
    try std.testing.expectEqualStrings("%unsupported", forms[4].list[0].symbol);
    try std.testing.expectEqualStrings("#inst", forms[4].list[1].string);
    try std.testing.expectError(error.Unsupported, readAll(a, "#foo 1"));
    // In a branch that is not taken, any tag reads and is dropped.
    const c = try readAll(a, "#?(:cljs #js {:a 1} :jank #cpp (f) :default 1) [#?@(:cljs [#foo 2 #bar/baz 3] :default [4])]");
    try std.testing.expectEqual(1, c[0].int);
    try std.testing.expectEqual(4, c[1].vector[0].int);
    // An auto-resolved keyword keeps its second colon for the expander.
    try std.testing.expectEqualStrings(":k", (try readAll(a, "::k"))[0].keyword);
}
