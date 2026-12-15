//! The syntax of numbers, which the source reader and the runtime reader share.
//! It is the syntax of Clojure. clozy has no big integers, big decimals or
//! ratios, so 1N reads as an integer, 1.5M as a float, 4/2 as the integer 2
//! and 1/2 as the float 0.5. A number that does not fit in 64 bits is an
//! error, so that no value is read wrong without a sign.
const std = @import("std");

pub const Number = union(enum) {
    int: i64,
    float: f64,
};

/// Read a token that starts with a digit, or with a sign and a digit.
pub fn parse(tok: []const u8) error{BadNumber}!Number {
    if (std.mem.indexOfScalar(u8, tok, '/')) |slash| return ratio(tok[0..slash], tok[slash + 1 ..]);
    const last = tok[tok.len - 1];
    // In a radix integer, N is a digit: 36rZN.
    if (last == 'N' and std.mem.indexOfAny(u8, tok, "rR") == null) {
        return .{ .int = try integer(tok[0 .. tok.len - 1]) orelse return error.BadNumber };
    }
    if (last == 'M') {
        if (!isDecimal(tok[0 .. tok.len - 1])) return error.BadNumber;
        return .{ .float = try float(tok[0 .. tok.len - 1]) };
    }
    if (try integer(tok)) |n| return .{ .int = n };
    if (!isDecimal(tok)) return error.BadNumber;
    return .{ .float = try float(tok) };
}

/// An integer: 42, 0x2A (hex), 052 (octal) or 2r101010 (radix 2 to 36), each
/// with an optional sign. Gives null when the token is not an integer, so that
/// the caller can try a float. A leading 0 followed by a digit that is not
/// octal is an error, as in Clojure.
fn integer(tok: []const u8) error{BadNumber}!?i64 {
    if (tok.len == 0) return null;
    const negative = tok[0] == '-';
    const body = if (tok[0] == '-' or tok[0] == '+') tok[1..] else tok;
    if (body.len == 0) return null;
    var base: u8 = 10;
    var digits = body;
    if (body.len > 2 and body[0] == '0' and (body[1] == 'x' or body[1] == 'X')) {
        base = 16;
        digits = body[2..];
    } else if (std.mem.indexOfAny(u8, body, "rR")) |r| {
        // The radix is 1 or 2 decimal digits with no leading 0.
        if (r == 0 or r > 2 or body[0] == '0' or r + 1 == body.len) return null;
        base = std.fmt.parseUnsigned(u8, body[0..r], 10) catch return null;
        if (base < 2 or base > 36) return error.BadNumber;
        digits = body[r + 1 ..];
    } else if (body.len > 1 and body[0] == '0') {
        base = 8;
        digits = body[1..];
    }
    var magnitude: u64 = 0;
    for (digits) |c| {
        const d = std.fmt.charToDigit(c, base) catch {
            // 08 and 0129 are not numbers in Clojure. 0.5 and 07e1 are floats.
            if (base == 8 and std.mem.indexOfNone(u8, digits, "0123456789") == null) return error.BadNumber;
            if (base == 10 or base == 8) return null;
            return error.BadNumber;
        };
        magnitude = std.math.mul(u64, magnitude, base) catch return error.BadNumber;
        magnitude = std.math.add(u64, magnitude, d) catch return error.BadNumber;
    }
    return try signed(negative, magnitude);
}

fn signed(negative: bool, magnitude: u64) error{BadNumber}!i64 {
    const limit: u64 = if (negative) @as(u64, 1) << 63 else std.math.maxInt(i64);
    if (magnitude > limit) return error.BadNumber;
    if (negative) return if (magnitude == limit) std.math.minInt(i64) else -@as(i64, @intCast(magnitude));
    return @intCast(magnitude);
}

/// The syntax of a float in Clojure, without M: [-+]?[0-9]+(\.[0-9]*)?([eE][-+]?[0-9]+)?
/// An integer such as 08 matches too, and leading zeros are allowed.
fn isDecimal(tok: []const u8) bool {
    var i: usize = 0;
    if (i < tok.len and (tok[i] == '-' or tok[i] == '+')) i += 1;
    const int_start = i;
    while (i < tok.len and std.ascii.isDigit(tok[i])) i += 1;
    if (i == int_start) return false;
    if (i < tok.len and tok[i] == '.') {
        i += 1;
        while (i < tok.len and std.ascii.isDigit(tok[i])) i += 1;
    }
    if (i < tok.len and (tok[i] == 'e' or tok[i] == 'E')) {
        i += 1;
        if (i < tok.len and (tok[i] == '-' or tok[i] == '+')) i += 1;
        const exp_start = i;
        while (i < tok.len and std.ascii.isDigit(tok[i])) i += 1;
        if (i == exp_start) return false;
    }
    return i == tok.len;
}

fn float(tok: []const u8) error{BadNumber}!f64 {
    return std.fmt.parseFloat(f64, tok) catch error.BadNumber;
}

/// n/d with a decimal numerator that can have a sign and a decimal
/// denominator that cannot. Like Clojure, a ratio that divides is an integer.
/// Other ratios are floats, as clozy's / gives. A zero denominator is an error.
fn ratio(num: []const u8, den: []const u8) error{BadNumber}!Number {
    if (num.len == 0 or den.len == 0) return error.BadNumber;
    const negative = num[0] == '-';
    const n = try decimalDigits(if (num[0] == '-' or num[0] == '+') num[1..] else num);
    const d = try decimalDigits(den);
    if (d == 0) return error.BadNumber;
    if (n % d == 0) return .{ .int = try signed(negative, n / d) };
    const f = @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(d));
    return .{ .float = if (negative) -f else f };
}

fn decimalDigits(digits: []const u8) error{BadNumber}!u64 {
    if (digits.len == 0) return error.BadNumber;
    var n: u64 = 0;
    for (digits) |c| {
        if (!std.ascii.isDigit(c)) return error.BadNumber;
        n = std.math.mul(u64, n, 10) catch return error.BadNumber;
        n = std.math.add(u64, n, c - '0') catch return error.BadNumber;
    }
    return n;
}

fn expectInt(want: i64, tok: []const u8) !void {
    try std.testing.expectEqual(Number{ .int = want }, try parse(tok));
}

fn expectFloat(want: f64, tok: []const u8) !void {
    try std.testing.expectEqual(Number{ .float = want }, try parse(tok));
}

test "integers" {
    for ([_]struct { i64, []const u8 }{
        .{ 42, "42" },   .{ -7, "-7" },              .{ 0, "0" },                                      .{ 0, "-0" },
        .{ 31, "0x1F" }, .{ -255, "-0Xff" },         .{ 16, "+0x10" },                                 .{ 15, "017" },
        .{ -8, "-010" }, .{ 5, "2r101" },            .{ 1295, "36rZz" },                               .{ -255, "-16rFF" },
        .{ 15, "8R17" }, .{ 36 * 35 + 23, "36rZN" }, .{ std.math.minInt(i64), "-0x8000000000000000" }, .{ std.math.maxInt(i64), "0x7FFFFFFFFFFFFFFF" },
    }) |case| try expectInt(case[0], case[1]);
}

test "N, M and ratios" {
    for ([_]struct { i64, []const u8 }{
        .{ 1, "1N" },  .{ -3, "-3N" }, .{ 0, "0N" },    .{ 31, "0x1FN" }, .{ 15, "017N" },
        .{ 2, "4/2" }, .{ 0, "0/5" },  .{ -3, "-6/2" }, .{ 1, "+02/02" },
    }) |case| try expectInt(case[0], case[1]);
    for ([_]struct { f64, []const u8 }{
        .{ 1.0, "1M" },   .{ -2.0, "-2M" },  .{ 1.5, "1.5M" },  .{ 1000.0, "1e3M" },      .{ 8.0, "08M" },
        .{ 0.2, "0.2M" }, .{ 0.5, "1/2" },   .{ -0.5, "-1/2" }, .{ 2.0 / 3.0, "+02/03" }, .{ 8.5, "08.5" },
        .{ 1.0, "1." },   .{ 70.0, "07e1" }, .{ 0.5, "0.5" },
    }) |case| try expectFloat(case[0], case[1]);
}

test "bad numbers" {
    // As in Clojure: no octal 8 or 9, radix 2 to 36, digits below the radix,
    // N only on integers, M only on decimals, no zero denominator, and no
    // sign on the denominator. Values beyond 64 bits are errors, because
    // clozy has no big integers.
    for ([_][]const u8{
        "08",                  "0129",  "1r0",                  "37r1",                  "2r102", "0x1G", "0x",     "2r",  "0x8000000000000000",
        "-0x8000000000000001", "1_000", "99999999999999999999", "99999999999999999999N", "08N",   "1.5N", "N",      "1NN", "0x10M",
        "1/0",                 "0/0",   "1/-2",                 "1/2N",                  "1.5/2", "1/",   "2r101N", "1e",  "1.5.5",
        "1x",
    }) |tok| try std.testing.expectError(error.BadNumber, parse(tok));
}
