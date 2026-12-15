//! UTF-8 in strings. A string is bytes. A character is a code point: `count`,
//! `subs`, `nth`, `seq` and `index-of` count code points, not bytes.
//!
//! Bytes that are not valid UTF-8 are not an error. Each such byte is one
//! character of its own, so a string of any bytes can be read and cut.
//!
//! The case functions know the letters of Latin (with the Latin-1 supplement,
//! Latin Extended-A and Latin Extended Additional), Greek, Cyrillic, Armenian
//! and the wide Latin letters. They do not know the rest of Unicode, and a
//! character without a mapping stays as it is. The only letter that maps to
//! two letters is the sharp s: its upper case is "SS".
const std = @import("std");

/// The number of bytes of the character at the start of `s`: 1 when the start
/// is not the start of a valid sequence.
pub fn charLen(s: []const u8) usize {
    if (s.len == 0) return 0;
    const n: usize = switch (s[0]) {
        0xc2...0xdf => 2,
        0xe0...0xef => 3,
        0xf0...0xf4 => 4,
        else => return 1,
    };
    if (s.len < n) return 1;
    for (s[1..n]) |c| if (c & 0xc0 != 0x80) return 1;
    return n;
}

/// The code point of the character at the start of `s`, or null for a byte
/// that is not valid UTF-8.
pub fn decode(s: []const u8) ?u21 {
    const n = charLen(s);
    if (n == 1) return if (s[0] < 0x80) s[0] else null;
    return std.unicode.utf8Decode(s[0..n]) catch null;
}

/// The number of characters.
pub fn count(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += charLen(s[i..]);
    return n;
}

/// The byte position of the character number `index`, or the end of the
/// string when `index` is the number of characters. Null past that.
pub fn offsetOf(s: []const u8, index: usize) ?usize {
    var i: usize = 0;
    var n: usize = 0;
    while (n < index) : (n += 1) {
        if (i >= s.len) return null;
        i += charLen(s[i..]);
    }
    return i;
}

/// The number of characters before the byte position `offset`.
pub fn indexAt(s: []const u8, offset: usize) usize {
    return count(s[0..@min(offset, s.len)]);
}

// Case

fn inRange(cp: u21, lo: u21, hi: u21) bool {
    return cp >= lo and cp <= hi;
}

/// The code point as a lower case letter.
pub fn lower(cp: u21) u21 {
    return switch (cp) {
        'A'...'Z' => cp + 32,
        0xc0...0xd6, 0xd8...0xde => cp + 32,
        0x130 => 'i',
        0x100...0x12f, 0x132...0x137 => if (cp % 2 == 0) cp + 1 else cp,
        0x139...0x148 => if (cp % 2 == 1) cp + 1 else cp,
        0x14a...0x177 => if (cp % 2 == 0) cp + 1 else cp,
        0x178 => 0xff,
        0x179...0x17e => if (cp % 2 == 1) cp + 1 else cp,
        0x386 => 0x3ac,
        0x388...0x38a => cp + 37,
        0x38c => 0x3cc,
        0x38e, 0x38f => cp + 63,
        0x391...0x3a1, 0x3a3...0x3ab => cp + 32,
        0x400...0x40f => cp + 80,
        0x410...0x42f => cp + 32,
        0x460...0x481, 0x48a...0x4bf, 0x4d0...0x52f => if (cp % 2 == 0) cp + 1 else cp,
        0x4c1...0x4ce => if (cp % 2 == 1) cp + 1 else cp,
        0x531...0x556 => cp + 48,
        0x1e00...0x1e95, 0x1ea0...0x1eff => if (cp % 2 == 0) cp + 1 else cp,
        0xff21...0xff3a => cp + 32,
        else => cp,
    };
}

/// The code point as an upper case letter. The sharp s has none: see `mapCase`.
pub fn upper(cp: u21) u21 {
    return switch (cp) {
        'a'...'z' => cp - 32,
        0xb5 => 0x39c,
        0xe0...0xf6, 0xf8...0xfe => cp - 32,
        0xff => 0x178,
        0x131 => 'I',
        0x100...0x12f, 0x132...0x137 => if (cp % 2 == 1) cp - 1 else cp,
        0x139...0x148 => if (cp % 2 == 0) cp - 1 else cp,
        0x14a...0x177 => if (cp % 2 == 1) cp - 1 else cp,
        0x17a...0x17e => if (cp % 2 == 0) cp - 1 else cp,
        0x17f => 'S',
        0x3ac => 0x386,
        0x3ad...0x3af => cp - 37,
        0x3b1...0x3c1, 0x3c3...0x3cb => cp - 32,
        0x3c2 => 0x3a3,
        0x3cc => 0x38c,
        0x3cd, 0x3ce => cp - 63,
        0x430...0x44f => cp - 32,
        0x450...0x45f => cp - 80,
        0x460...0x481, 0x48a...0x4bf, 0x4d0...0x52f => if (cp % 2 == 1) cp - 1 else cp,
        0x4c2...0x4cf => if (cp % 2 == 0) cp - 1 else cp,
        0x561...0x586 => cp - 48,
        0x1e00...0x1e95, 0x1ea0...0x1eff => if (cp % 2 == 1) cp - 1 else cp,
        0xff41...0xff5a => cp - 32,
        else => cp,
    };
}

pub const Case = enum { upper, lower, capitalize };

/// Append the string with the case changed. `out` is a function that takes bytes.
pub fn mapCase(s: []const u8, how: Case, out: anytype) void {
    var i: usize = 0;
    var first = true;
    while (i < s.len) {
        const n = charLen(s[i..]);
        const piece = s[i..][0..n];
        i += n;
        const to_upper = switch (how) {
            .upper => true,
            .lower => false,
            .capitalize => first,
        };
        first = false;
        const cp = decode(piece) orelse {
            out.append(piece);
            continue;
        };
        if (to_upper and cp == 0xdf) {
            out.append("SS");
            continue;
        }
        const mapped = if (to_upper) upper(cp) else lower(cp);
        if (mapped == cp) {
            out.append(piece);
            continue;
        }
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(mapped, &buf) catch {
            out.append(piece);
            continue;
        };
        out.append(buf[0..len]);
    }
}

// Width on a terminal

/// The number of columns of a code point on a terminal: 0 for a control
/// character, a combining mark and an invisible format character, 2 for the
/// wide characters of East Asian scripts and for emoji, and 1 otherwise.
///
/// The ranges are the common ones, not the whole Unicode table. A rare
/// character can be wrong by one column.
pub fn width(cp: u21) u2 {
    if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0)) return 0;
    if (cp < 0x300) return 1;
    return switch (cp) {
        0x300...0x36f,
        0x483...0x489,
        0x591...0x5bd,
        0x5bf,
        0x5c1...0x5c2,
        0x5c4...0x5c5,
        0x610...0x61a,
        0x64b...0x65f,
        0x670,
        0x6d6...0x6dc,
        0x6df...0x6e4,
        0x6e7...0x6e8,
        0x6ea...0x6ed,
        0x900...0x902,
        0x93a,
        0x93c,
        0x941...0x948,
        0x94d,
        0xe31,
        0xe34...0xe3a,
        0xe47...0xe4e,
        0x1ab0...0x1aff,
        0x1dc0...0x1dff,
        0x200b...0x200f,
        0x2028...0x202e,
        0x2060...0x2064,
        0x20d0...0x20ff,
        0xfe00...0xfe0f,
        0xfe20...0xfe2f,
        0xfeff,
        0xe0100...0xe01ef,
        => 0,
        0x1100...0x115f,
        0x231a...0x231b,
        0x2329...0x232a,
        0x23e9...0x23ec,
        0x23f0,
        0x23f3,
        0x25fd...0x25fe,
        0x2614...0x2615,
        0x2648...0x2653,
        0x267f,
        0x2693,
        0x26a1,
        0x26aa...0x26ab,
        0x26bd...0x26be,
        0x26c4...0x26c5,
        0x26ce,
        0x26d4,
        0x26ea,
        0x26f2...0x26f3,
        0x26f5,
        0x26fa,
        0x26fd,
        0x2705,
        0x270a...0x270b,
        0x2728,
        0x274c,
        0x274e,
        0x2753...0x2755,
        0x2757,
        0x2795...0x2797,
        0x27b0,
        0x27bf,
        0x2b1b...0x2b1c,
        0x2b50,
        0x2b55,
        0x2e80...0x303e,
        0x3041...0x33ff,
        0x3400...0x4dbf,
        0x4e00...0x9fff,
        0xa000...0xa4cf,
        0xa960...0xa97f,
        0xac00...0xd7a3,
        0xf900...0xfaff,
        0xfe10...0xfe19,
        0xfe30...0xfe6f,
        0xff01...0xff60,
        0xffe0...0xffe6,
        0x1f004,
        0x1f0cf,
        0x1f18e,
        0x1f191...0x1f19a,
        0x1f200...0x1f251,
        0x1f300...0x1f64f,
        0x1f680...0x1f6ff,
        0x1f900...0x1f9ff,
        0x1fa70...0x1faff,
        0x20000...0x3fffd,
        => 2,
        else => 1,
    };
}

/// The number of columns of the string.
pub fn displayWidth(s: []const u8) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const n = charLen(s[i..]);
        total += if (decode(s[i..][0..n])) |cp| width(cp) else 1;
        i += n;
    }
    return total;
}

/// The number of bytes of the longest start of the string that fits in
/// `columns`. A character is not cut.
pub fn fitWidth(s: []const u8, columns: usize) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const n = charLen(s[i..]);
        total += if (decode(s[i..][0..n])) |cp| width(cp) else 1;
        if (total > columns) break;
        i += n;
    }
    return i;
}

test "width" {
    try std.testing.expectEqual(@as(usize, 5), displayWidth("hello"));
    try std.testing.expectEqual(@as(usize, 5), displayWidth("héllo"));
    try std.testing.expectEqual(@as(usize, 6), displayWidth("日本語"));
    // A letter with a combining mark is one column.
    try std.testing.expectEqual(@as(usize, 1), displayWidth("e\u{301}"));
    try std.testing.expectEqual(@as(usize, 2), displayWidth("😀"));
    try std.testing.expectEqual(@as(usize, 0), displayWidth("\x1b"));
    // A wide character is not cut: 4 columns hold two of the three.
    try std.testing.expectEqual(@as(usize, 6), fitWidth("日本語", 4));
    try std.testing.expectEqual(@as(usize, 3), fitWidth("日本語", 3));
    try std.testing.expectEqual(@as(usize, 0), fitWidth("日本語", 1));
    try std.testing.expectEqual(@as(usize, 5), fitWidth("hello", 9));
}

test "characters" {
    try std.testing.expectEqual(@as(usize, 5), count("héllo"));
    try std.testing.expectEqual(@as(usize, 6), count("héllo"[0..]) + 1);
    try std.testing.expectEqual(@as(?usize, 3), offsetOf("héllo", 2));
    try std.testing.expectEqual(@as(?usize, 6), offsetOf("héllo", 5));
    try std.testing.expectEqual(@as(?usize, null), offsetOf("héllo", 6));
    // A byte that is not UTF-8 is a character.
    try std.testing.expectEqual(@as(usize, 3), count("a\xffb"));
    try std.testing.expectEqual(@as(usize, 2), count("\xc3a"));
    try std.testing.expectEqual(@as(u21, 0xc9), upper(0xe9));
    try std.testing.expectEqual(@as(u21, 0x416), upper(0x436));
    try std.testing.expectEqual(@as(u21, 0x3c9), lower(0x3a9));
}
