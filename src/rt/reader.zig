//! Text to values: the reader of the language, in the runtime. It reads a
//! file of data (EDN) and the code of a program that `clozy.eval` runs.
//!
//! Lists, vectors, maps, sets, strings, numbers, keywords and symbols are
//! read as values. 'x is (quote x), `x is (syntax-quote x), ~x is (unquote x),
//! ~@x is (unquote-splicing x) and @x is (deref x). #_ drops the next form,
//! ^meta drops the meta data, and #(... %1 %2 %&) is a (fn [...] ...). A
//! character such as \a reads as a string of one character. #'x reads as
//! (var x) and #"re" as (re-pattern "re"). There are no tagged values.
const std = @import("std");
const v = @import("val.zig");
const vec = @import("vec.zig");
const hamt = @import("hamt.zig");
const hset = @import("hset.zig");
const seq = @import("seq.zig");
const err = @import("err.zig");
const L = @import("layout.zig");
const memory = @import("memory.zig");
const number = @import("number.zig");
const char = @import("char.zig");
const Value = v.Value;

/// The runtime stack is small. Deeper text is an error.
const max_depth = 128;

/// The arguments that a #(...) uses.
const FnLiteral = struct {
    max_arg: u8 = 0,
    rest: bool = false,
};

const Parser = struct {
    text: []const u8,
    pos: usize = 0,
    fn_literal: ?*FnLiteral = null,

    fn fail(p: *Parser, what: []const u8) noreturn {
        var buf: [96]u8 = undefined;
        err.fatal(std.fmt.bufPrint(&buf, "ReadError: {s} at byte {d}", .{ what, p.pos }) catch "ReadError");
    }

    fn peek(p: *Parser) u8 {
        return if (p.pos < p.text.len) p.text[p.pos] else 0;
    }

    fn skip(p: *Parser) void {
        while (p.pos < p.text.len) {
            switch (p.text[p.pos]) {
                ' ', '\t', '\r', '\n', ',' => p.pos += 1,
                ';' => while (p.pos < p.text.len and p.text[p.pos] != '\n') : (p.pos += 1) {},
                else => return,
            }
        }
    }

    fn isDelimiter(c: u8) bool {
        return switch (c) {
            ' ', '\t', '\r', '\n', ',', '(', ')', '[', ']', '{', '}', '"', ';', '\\' => true,
            else => false,
        };
    }

    fn wrap(p: *Parser, name: []const u8, depth: usize) Value {
        const inner = p.form(depth + 1);
        return seq.cons(v.symbol(name), seq.cons(inner, v.nil));
    }

    /// The next form. Fails at the end of the text.
    fn form(p: *Parser, depth: usize) Value {
        if (depth > max_depth) p.fail("nesting is too deep");
        p.skip();
        if (p.pos >= p.text.len) p.fail("unexpected end of text");
        switch (p.text[p.pos]) {
            '(' => return p.list(depth),
            '[' => return p.vector(depth),
            '{' => return p.map(depth),
            ')', ']', '}' => p.fail("unexpected closing bracket"),
            '"' => return p.string(),
            '\'' => {
                p.pos += 1;
                return p.wrap("quote", depth);
            },
            '`' => {
                p.pos += 1;
                return p.wrap("syntax-quote", depth);
            },
            '~' => {
                p.pos += 1;
                if (p.peek() == '@') {
                    p.pos += 1;
                    return p.wrap("unquote-splicing", depth);
                }
                return p.wrap("unquote", depth);
            },
            '@' => {
                p.pos += 1;
                return p.wrap("deref", depth);
            },
            '^' => {
                // Drop the meta data, keep the form.
                p.pos += 1;
                _ = p.form(depth + 1);
                return p.form(depth + 1);
            },
            '#' => return p.dispatch(depth),
            '\\' => return p.character(),
            else => return p.atom(),
        }
    }

    fn dispatch(p: *Parser, depth: usize) Value {
        p.pos += 1;
        switch (p.peek()) {
            '{' => return p.set(depth),
            '_' => {
                p.pos += 1;
                _ = p.form(depth + 1);
                return p.form(depth);
            },
            '(' => return p.fnLiteral(depth),
            '\'' => {
                p.pos += 1;
                return p.wrap("var", depth);
            },
            '"' => return p.regex(),
            '#' => {
                p.pos += 1;
                const start = p.pos;
                while (p.pos < p.text.len and !isDelimiter(p.text[p.pos])) p.pos += 1;
                const name = p.text[start..p.pos];
                if (std.mem.eql(u8, name, "Inf")) return v.newFloat(std.math.inf(f64));
                if (std.mem.eql(u8, name, "-Inf")) return v.newFloat(-std.math.inf(f64));
                if (std.mem.eql(u8, name, "NaN")) return v.newFloat(std.math.nan(f64));
                p.fail("unknown ## value");
            },
            else => p.fail("unsupported # syntax"),
        }
    }

    /// #"re" after the #: (re-pattern "re"), with the text as it is. A backslash
    /// keeps the next character, so \" does not end it.
    fn regex(p: *Parser) Value {
        p.pos += 1;
        const start = p.pos;
        while (true) {
            if (p.pos >= p.text.len) p.fail("unterminated regular expression");
            switch (p.text[p.pos]) {
                '"' => break,
                '\\' => p.pos += 2,
                else => p.pos += 1,
            }
        }
        const text = v.newString(p.text[start..p.pos]);
        p.pos += 1;
        return seq.cons(v.symbol("re-pattern"), seq.cons(text, v.nil));
    }

    /// The items up to the closing bracket, in a vector.
    fn items(p: *Parser, closer: u8, depth: usize) Value {
        p.pos += 1;
        var out = vec.Buf.init(8);
        while (true) {
            p.skip();
            if (p.pos >= p.text.len) p.fail("unexpected end of text");
            if (p.text[p.pos] == closer) {
                p.pos += 1;
                return out.finish();
            }
            // #_ before the closing bracket leaves nothing to read.
            if (p.text[p.pos] == '#' and p.pos + 1 < p.text.len and p.text[p.pos + 1] == '_') {
                p.pos += 2;
                _ = p.form(depth + 1);
                continue;
            }
            out.push(p.form(depth + 1));
        }
    }

    fn list(p: *Parser, depth: usize) Value {
        const xs = p.items(')', depth);
        if (vec.count(xs) == 0) return seq.emptyList();
        return seq.listOfVector(xs);
    }

    fn vector(p: *Parser, depth: usize) Value {
        return p.items(']', depth);
    }

    fn map(p: *Parser, depth: usize) Value {
        const xs = p.items('}', depth);
        const n = vec.count(xs);
        if (n % 2 != 0) p.fail("a map needs an even number of forms");
        var out = hamt.empty();
        var i: usize = 0;
        while (i < n) : (i += 2) out = hamt.assoc(out, vec.nth(xs, i).?, vec.nth(xs, i + 1).?);
        return out;
    }

    fn set(p: *Parser, depth: usize) Value {
        const xs = p.items('}', depth);
        var out = hset.empty();
        for (0..vec.count(xs)) |i| out = hset.add(out, vec.nth(xs, i).?);
        return out;
    }

    /// #(f %1 %2): a function. % is %1, and %& is the rest.
    fn fnLiteral(p: *Parser, depth: usize) Value {
        if (p.fn_literal != null) p.fail("#() cannot be nested");
        var lit: FnLiteral = .{};
        p.fn_literal = &lit;
        defer p.fn_literal = null;
        const body = p.list(depth);
        var params = vec.empty();
        var name_buf: [4]u8 = undefined;
        var i: u8 = 1;
        while (i <= lit.max_arg) : (i += 1) {
            const name = std.fmt.bufPrint(&name_buf, "%{d}", .{i}) catch unreachable;
            params = vec.conj(params, v.symbol(name));
        }
        if (lit.rest) {
            params = vec.conj(params, v.symbol("&"));
            params = vec.conj(params, v.symbol("%&"));
        }
        const rest = seq.cons(params, seq.cons(body, v.nil));
        return seq.cons(v.symbol("fn"), rest);
    }

    /// \c at the backslash: a string of one character, as there is no character type.
    fn character(p: *Parser) Value {
        p.pos += 1;
        if (p.pos >= p.text.len) p.fail("unexpected end of text");
        const len = char.tokenLen(p.text[p.pos..], isDelimiter);
        const cp = char.parse(p.text[p.pos..][0..len]) catch p.fail("bad character");
        p.pos += len;
        var utf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &utf) catch p.fail("bad character");
        return v.newString(utf[0..n]);
    }

    fn string(p: *Parser) Value {
        p.pos += 1;
        const start = p.pos;
        var i = p.pos;
        var plain = true;
        while (true) : (i += 1) {
            if (i >= p.text.len) p.fail("unterminated string");
            const c = p.text[i];
            if (c == '"') break;
            if (c == '\\') {
                plain = false;
                i += 1;
            }
        }
        if (plain) {
            p.pos = i + 1;
            return v.newString(p.text[start..i]);
        }
        // A decoded string is not longer than the text of it.
        const raw_len = i - start;
        const obj = v.newObject(v.Kind.string, 1 + (raw_len + 7) / 8);
        const out: [*]u8 = memory.ptr(@as(usize, @intCast(obj)) + 16);
        var n: usize = 0;
        while (p.pos < i) {
            const c = p.text[p.pos];
            p.pos += 1;
            if (c != '\\') {
                out[n] = c;
                n += 1;
                continue;
            }
            const e = p.text[p.pos];
            p.pos += 1;
            switch (e) {
                '"', '\\', '/' => {
                    out[n] = e;
                    n += 1;
                },
                'n' => {
                    out[n] = '\n';
                    n += 1;
                },
                't' => {
                    out[n] = '\t';
                    n += 1;
                },
                'r' => {
                    out[n] = '\r';
                    n += 1;
                },
                'b' => {
                    out[n] = 8;
                    n += 1;
                },
                'f' => {
                    out[n] = 12;
                    n += 1;
                },
                'u' => {
                    if (p.pos + 4 > i) p.fail("bad escape");
                    const cp = std.fmt.parseInt(u21, p.text[p.pos..][0..4], 16) catch p.fail("bad escape");
                    p.pos += 4;
                    n += std.unicode.utf8Encode(cp, out[n..][0..4]) catch p.fail("bad escape");
                },
                else => p.fail("bad escape"),
            }
        }
        p.pos = i + 1;
        v.set(obj, 0, n);
        return obj;
    }

    fn atom(p: *Parser) Value {
        const start = p.pos;
        while (p.pos < p.text.len and !isDelimiter(p.text[p.pos])) p.pos += 1;
        const tok = p.text[start..p.pos];
        if (tok.len == 0) p.fail("unexpected character");
        if (std.mem.eql(u8, tok, "nil")) return v.nil;
        if (std.mem.eql(u8, tok, "true")) return v.true_;
        if (std.mem.eql(u8, tok, "false")) return v.false_;
        if (tok[0] == ':') {
            if (tok.len == 1) p.fail("a keyword needs a name");
            return v.keyword(tok[1..]);
        }
        const numeric = std.ascii.isDigit(tok[0]) or
            (tok.len > 1 and (tok[0] == '-' or tok[0] == '+') and std.ascii.isDigit(tok[1]));
        if (numeric) {
            switch (number.parse(tok) catch p.fail("bad number")) {
                .int => |n| {
                    if (n > L.fix_max or n < L.fix_min) p.fail("number is too large");
                    return v.fix(n);
                },
                .float => |f| return v.newFloat(f),
            }
        }
        if (p.fn_literal) |lit| {
            if (tok[0] == '%') {
                if (tok.len == 1) {
                    lit.max_arg = @max(lit.max_arg, 1);
                    return v.symbol("%1");
                }
                if (std.mem.eql(u8, tok, "%&")) {
                    lit.rest = true;
                    return v.symbol("%&");
                }
                // Clojure allows %1 to %20.
                if (tok[1] != '0') {
                    if (std.fmt.parseUnsigned(u8, tok[1..], 10)) |n| {
                        if (n <= 20) {
                            lit.max_arg = @max(lit.max_arg, n);
                            return v.symbol(tok);
                        }
                    } else |_| {}
                }
            }
        }
        return v.symbol(tok);
    }
};

/// The first form of the text. When there is none (the text is empty, or has
/// only white space and comments), this is `eof`, or an error without it.
pub fn readOne(text: []const u8, eof: ?Value) Value {
    var p: Parser = .{ .text = text };
    if (eof) |value| {
        p.skip();
        if (p.pos >= p.text.len) return value;
    }
    return p.form(0);
}

/// All the forms of the text, in a vector.
pub fn readAll(text: []const u8) Value {
    var p: Parser = .{ .text = text };
    var out = vec.Buf.init(8);
    while (true) {
        p.skip();
        if (p.pos >= p.text.len) return out.finish();
        if (p.text[p.pos] == '#' and p.pos + 1 < p.text.len and p.text[p.pos + 1] == '_') {
            p.pos += 2;
            _ = p.form(1);
            continue;
        }
        out.push(p.form(0));
    }
}
