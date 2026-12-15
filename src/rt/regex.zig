//! Regular expressions, on top of vendor/zoptia0regex (a port of Go's regexp,
//! the RE2 syntax, ADR 0022).
//!
//! A pattern value is an object of kind `regex`: word 0 is the source string,
//! word 1 the number of groups. The compiled program is not in the object. A
//! small cache keeps compiled programs by source, so the collector needs no
//! finalizer, and a literal in a loop does not compile again and again.
const std = @import("std");
const zregex = @import("regex");
const v = @import("val.zig");
const vec = @import("vec.zig");
const seq = @import("seq.zig");
const err = @import("err.zig");
const utf8 = @import("utf8.zig");
const strfns = @import("strfns.zig");
const Value = v.Value;
const nil = v.nil;
const fatal = err.fatal;

/// The memory of the compiled programs and of the search state is in the C
/// heap. It is not part of the heap of the VM, and the heap limit does not
/// count it.
const gpa = std.heap.c_allocator;

const cache_size = 32;

const Entry = struct {
    re: zregex.Regexp,
    source: []u8,
    anchored: bool,
};

var cache: [cache_size]?Entry = @splat(null);
var cache_next: usize = 0;

var scratch: zregex.Scratch = undefined;
var scratch_ready = false;

fn getScratch() *zregex.Scratch {
    if (!scratch_ready) {
        scratch = zregex.Scratch.init(gpa);
        scratch_ready = true;
    }
    return &scratch;
}

fn oom() noreturn {
    fatal("OutOfMemory");
}

fn failCompile(diag: zregex.Diagnostic) noreturn {
    const e = diag.err orelse fatal("InvalidRegex");
    if (e == error.OutOfMemory) oom();
    var buf: [512]u8 = undefined;
    var n: usize = 0;
    const texts = [_][]const u8{ "InvalidRegex: ", zregex.errorString(e), ": `", diag.expr, "`" };
    for (texts) |p| {
        const k = @min(p.len, buf.len - n);
        @memcpy(buf[n..][0..k], p[0..k]);
        n += k;
    }
    fatal(buf[0..n]);
}

/// Compile `src`. With `anchored`, the program only matches the whole
/// text: the source goes in a group between \A and \z.
fn compileNow(src: []const u8, anchored: bool) zregex.Regexp {
    var diag: zregex.Diagnostic = .{};
    if (!anchored) return zregex.compileDiagnostic(gpa, src, &diag) catch failCompile(diag);
    const open = "\\A(?:";
    const close = ")\\z";
    const text = gpa.alloc(u8, open.len + src.len + close.len) catch oom();
    defer gpa.free(text);
    @memcpy(text[0..open.len], open);
    @memcpy(text[open.len..][0..src.len], src);
    @memcpy(text[open.len + src.len ..][0..close.len], close);
    return zregex.compileDiagnostic(gpa, text, &diag) catch failCompile(diag);
}

/// The compiled program of a source. The pointer stays valid until the next
/// call, which may evict the entry.
fn program(src: []const u8, anchored: bool) *const zregex.Regexp {
    for (&cache) |*slot| {
        if (slot.*) |*e| {
            if (e.anchored == anchored and std.mem.eql(u8, e.source, src)) return &e.re;
        }
    }
    const re = compileNow(src, anchored);
    const copy = gpa.dupe(u8, src) catch oom();
    const slot = &cache[cache_next];
    cache_next = (cache_next + 1) % cache_size;
    if (slot.*) |*old| {
        old.re.deinit();
        gpa.free(old.source);
    }
    slot.* = .{ .re = re, .source = copy, .anchored = anchored };
    return &slot.*.?.re;
}

pub fn isRegex(x: Value) bool {
    return v.isKind(x, v.Kind.regex);
}

/// The text of the pattern, as it was written.
pub fn source(x: Value) []const u8 {
    return v.stringBytes(v.get(x, 0));
}

fn programOf(x: Value, anchored: bool) *const zregex.Regexp {
    return program(source(x), anchored);
}

/// The pattern of a string, or the pattern itself. Throws when the text is not
/// a regular expression.
pub fn pattern(x: Value) Value {
    if (isRegex(x)) return x;
    if (!v.isKind(x, v.Kind.string)) fatal("TypeMismatch");
    const re = program(v.stringBytes(x), false);
    const obj = v.newObject(v.Kind.regex, 2);
    v.set(obj, 0, x);
    v.setNum(obj, 1, re.numSubexp());
    return obj;
}

fn slice(s: []const u8, from: i64, to: i64) []const u8 {
    return s[@intCast(from)..@intCast(to)];
}

/// What re-find gives for a match: the text when the pattern has no group,
/// else a vector of the text and the groups. A group that did not match is nil.
fn matchValue(s: []const u8, caps: []const i64) Value {
    if (caps.len == 2) return v.newString(slice(s, caps[0], caps[1]));
    var out = vec.Buf.init(caps.len / 2);
    var i: usize = 0;
    while (i < caps.len) : (i += 2) {
        out.push(if (caps[i] < 0) nil else v.newString(slice(s, caps[i], caps[i + 1])));
    }
    return out.finish();
}

/// The first match of the pattern in the text, or nil.
pub fn find(re: Value, s: []const u8) Value {
    const caps = (programOf(re, false).findSubmatchIndexScratch(getScratch(), s) catch oom()) orelse return nil;
    return matchValue(s, caps);
}

/// The match of the whole text, or nil.
pub fn matches(re: Value, s: []const u8) Value {
    const caps = (programOf(re, true).findSubmatchIndexScratch(getScratch(), s) catch oom()) orelse return nil;
    return matchValue(s, caps);
}

/// The list of all the matches, as re-find gives them. Nil when there are none.
pub fn all(re: Value, s: []const u8) Value {
    var out = vec.Buf.init(8);
    var it = programOf(re, false).matchesScratch(getScratch(), s, -1) catch oom();
    defer it.deinit();
    while (it.next() catch oom()) |caps| out.push(matchValue(s, caps));
    return seq.listOfVector(out.finish());
}

/// The vector [gaps matches] for at most `limit` matches (all when negative).
/// A gap is the text between two matches. There is one more gap than there are
/// matches. The program of a replace with a function uses it.
pub fn parts(re: Value, s: []const u8, limit: i64) Value {
    var gaps = vec.Buf.init(8);
    var found = vec.Buf.init(8);
    var it = programOf(re, false).matchesScratch(getScratch(), s, limit) catch oom();
    defer it.deinit();
    var at: usize = 0;
    while (it.next() catch oom()) |caps| {
        gaps.push(v.newString(s[at..@intCast(caps[0])]));
        found.push(matchValue(s, caps));
        at = @intCast(caps[1]);
    }
    gaps.push(v.newString(s[at..]));
    return vec.fromSlice(&.{ gaps.finish(), found.finish() });
}

/// Split as Java does. A positive `limit` is the largest number of pieces. With
/// zero, empty pieces at the end are dropped. A match of no width at the start
/// does not make an empty piece. `whole` is the text as a value, for the
/// result when nothing matches.
pub fn split(re: Value, s: []const u8, limit: i64, whole: Value) Value {
    var pieces = vec.Buf.init(16);
    var n: usize = 0;
    var at: usize = 0;
    var it = programOf(re, false).matchesScratch(getScratch(), s, -1) catch oom();
    defer it.deinit();
    while (it.next() catch oom()) |caps| {
        if (limit > 0 and n + 1 >= limit) break;
        const start: usize = @intCast(caps[0]);
        const end: usize = @intCast(caps[1]);
        if (end == 0) continue;
        pieces.push(v.newString(s[at..start]));
        n += 1;
        at = end;
    }
    if (n == 0) return vec.fromSlice(&.{whole});
    pieces.push(v.newString(s[at..]));
    n += 1;
    if (limit == 0) {
        while (n > 0 and v.stringBytes(pieces.slice()[n - 1]).len == 0) n -= 1;
        return vec.fromSlice(pieces.slice()[0..n]);
    }
    return pieces.finish();
}

/// Append a replacement to `b`. In the text, $n and ${name} are groups, and a
/// backslash keeps the next character.
fn expand(b: *strfns.Buf, re: *const zregex.Regexp, template: []const u8, s: []const u8, caps: []const i64) void {
    var i: usize = 0;
    while (i < template.len) {
        const c = template[i];
        if (c == '\\') {
            i += 1;
            if (i >= template.len) fatal("InvalidReplacement: a backslash at the end");
            const n = utf8.charLen(template[i..]);
            b.append(template[i..][0..n]);
            i += n;
        } else if (c == '$') {
            i += 1;
            if (i >= template.len) fatal("InvalidReplacement: a dollar sign at the end");
            var g: usize = undefined;
            if (template[i] == '{') {
                const close = std.mem.indexOfScalarPos(u8, template, i, '}') orelse fatal("InvalidReplacement: missing }");
                g = re.subexpIndex(template[i + 1 .. close]) orelse fatal("InvalidReplacement: no group of that name");
                i = close + 1;
            } else if (std.ascii.isDigit(template[i])) {
                g = template[i] - '0';
                i += 1;
                // More digits are part of the number while the group exists.
                while (i < template.len and std.ascii.isDigit(template[i])) {
                    const more = g * 10 + (template[i] - '0');
                    if (more > re.numSubexp()) break;
                    g = more;
                    i += 1;
                }
            } else fatal("InvalidReplacement: illegal group reference");
            if (g > re.numSubexp()) fatal("InvalidReplacement: no group of that number");
            if (caps[2 * g] >= 0) b.append(slice(s, caps[2 * g], caps[2 * g + 1]));
        } else {
            const end = std.mem.indexOfAnyPos(u8, template, i, "\\$") orelse template.len;
            b.append(template[i..end]);
            i = end;
        }
    }
}

/// The text with the first match, or each match, replaced. `str` is the text
/// as a value, and is the result when nothing matches.
pub fn replace(re: Value, str: Value, template: []const u8, every: bool) Value {
    const s = v.stringBytes(str);
    const prog = programOf(re, false);
    var b = strfns.Buf.init(s.len + 16);
    var it = prog.matchesScratch(getScratch(), s, if (every) -1 else 1) catch oom();
    defer it.deinit();
    var at: usize = 0;
    var found = false;
    while (it.next() catch oom()) |caps| {
        found = true;
        b.append(s[at..@intCast(caps[0])]);
        expand(&b, prog, template, s, caps);
        at = @intCast(caps[1]);
    }
    if (!found) return str;
    b.append(s[at..]);
    return b.finish();
}
