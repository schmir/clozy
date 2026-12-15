//! The syntax of characters, which the source reader and the runtime reader
//! share. It is the syntax of Clojure. clozy has no character type, so the
//! readers make a string of one character.
const std = @import("std");

/// The code point of a character token, without its backslash: a, newline,
/// u00e9 or o101. The token is at least one code point long.
pub fn parse(tok: []const u8) error{BadCharacter}!u21 {
    const first_len = std.unicode.utf8ByteSequenceLength(tok[0]) catch return error.BadCharacter;
    if (first_len == tok.len) return std.unicode.utf8Decode(tok) catch error.BadCharacter;
    const names = [_]struct { []const u8, u21 }{
        .{ "newline", '\n' }, .{ "space", ' ' },   .{ "tab", '\t' },
        .{ "backspace", 8 },  .{ "formfeed", 12 }, .{ "return", '\r' },
    };
    for (names) |name| if (std.mem.eql(u8, tok, name[0])) return name[1];
    if (tok[0] == 'u') {
        if (tok.len != 5) return error.BadCharacter;
        const cp = std.fmt.parseUnsigned(u16, tok[1..], 16) catch return error.BadCharacter;
        // A surrogate is half of a pair, not a character.
        if (cp >= 0xD800 and cp <= 0xDFFF) return error.BadCharacter;
        return cp;
    }
    if (tok[0] == 'o') {
        if (tok.len > 4) return error.BadCharacter;
        const cp = std.fmt.parseUnsigned(u16, tok[1..], 8) catch return error.BadCharacter;
        if (cp > 0o377) return error.BadCharacter;
        return @intCast(cp);
    }
    return error.BadCharacter;
}

/// How many bytes of `text` the token of a character takes, without its
/// backslash. The first code point is always part of it, so \( and \  are
/// characters. The token ends before a byte for which `delimiter` is true.
pub fn tokenLen(text: []const u8, comptime delimiter: fn (u8) bool) usize {
    if (text.len == 0) return 0;
    var i: usize = std.unicode.utf8ByteSequenceLength(text[0]) catch 1;
    i = @min(i, text.len);
    while (i < text.len and !delimiter(text[i])) i += 1;
    return i;
}

test "characters" {
    for ([_]struct { u21, []const u8 }{
        .{ 'a', "a" },        .{ '(', "(" },       .{ ' ', " " },      .{ '\\', "\\" },
        .{ 0xE9, "é" },
        .{ 0x65E5, "日" },
        .{ '\n', "newline" }, .{ ' ', "space" },   .{ '\t', "tab" },   .{ 8, "backspace" },
        .{ 12, "formfeed" },  .{ '\r', "return" }, .{ 0xE9, "u00e9" }, .{ 0xE9, "u00E9" },
        .{ 'A', "o101" },     .{ 0o377, "o377" },  .{ 'u', "u" },      .{ 'o', "o" },
        .{ 0, "o0" },
    }) |case| try std.testing.expectEqual(case[0], try parse(case[1]));
    for ([_][]const u8{ "ab", "Newline", "u12", "u123456", "uD800", "uDFFF", "o400", "o1234", "o8", "x41" }) |tok| {
        try std.testing.expectError(error.BadCharacter, parse(tok));
    }
}

test "token length" {
    const Delim = struct {
        fn f(c: u8) bool {
            return std.ascii.isWhitespace(c) or std.mem.indexOfScalar(u8, "()[]{}\",;\\", c) != null;
        }
    };
    try std.testing.expectEqual(1, tokenLen("a)", Delim.f));
    try std.testing.expectEqual(1, tokenLen("()", Delim.f));
    try std.testing.expectEqual(7, tokenLen("newline x", Delim.f));
    try std.testing.expectEqual(2, tokenLen("é b", Delim.f));
    try std.testing.expectEqual(1, tokenLen("a\\b", Delim.f));
}
