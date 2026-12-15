//! Payload embedding. A packed executable is the runtime binary followed by
//! the bytecode and a trailer: [payload][u64 length][8-byte magic].
//!
//! The runtime finds the payload by reading the trailer of its own file.
//!
//! `pack` compresses the payload with LZ4 (lz4.zig), which makes a packed
//! program about a third of the size and decodes fast. Then the magic is
//! `magic_lz4`, and the payload is [u64 length of the bytecode][u64 Wyhash
//! of the bytecode][the LZ4 block]. A payload with `magic` is the bytecode as
//! it is. The stub reads only what the clozy of the same version writes: a
//! program carries its own stub.
const std = @import("std");
const lz4 = @import("lz4.zig");
const sys = @import("sys.zig");

const magic = "CLOZY_PL";
const magic_lz4 = "CLOZY_P4";
const trailer_len = 8 + magic.len;
const header_len = 16;

fn knownMagic(t: []const u8) bool {
    return std.mem.eql(u8, t, magic) or std.mem.eql(u8, t, magic_lz4);
}

/// The bytecode compressed as `pack` writes it. Caller owns the result.
pub fn compress(gpa: std.mem.Allocator, bytecode: []const u8) ![]u8 {
    const block = try lz4.compress(gpa, bytecode);
    defer gpa.free(block);
    const out = try gpa.alloc(u8, header_len + block.len);
    std.mem.writeInt(u64, out[0..8], bytecode.len, .little);
    std.mem.writeInt(u64, out[8..16], std.hash.Wyhash.hash(0, bytecode), .little);
    @memcpy(out[header_len..], block);
    return out;
}

/// The bytecode of a payload that `compress` made. Caller owns the result.
pub fn decompress(gpa: std.mem.Allocator, data: []const u8) ![]u8 {
    if (data.len < header_len) return error.Damaged;
    // The length is not in the checksum. LZ4 gives at most 255 bytes for
    // each byte of input, so a larger length is damage, not a reason for a
    // huge allocation.
    const stored = std.mem.readInt(u64, data[0..8], .little);
    if (stored > @as(u64, data.len) * 255) return error.Damaged;
    const buf = try gpa.alloc(u8, @intCast(stored));
    errdefer gpa.free(buf);
    try lz4.decompress(data[header_len..], buf);
    if (std.hash.Wyhash.hash(0, buf) != std.mem.readInt(u64, data[8..16], .little)) return error.Damaged;
    return buf;
}

pub const Range = struct { start: usize, end: usize };

/// Locate the payload in `bytes`. Null when there is none.
pub fn find(bytes: []const u8) ?Range {
    if (bytes.len < trailer_len) return null;
    const t = bytes[bytes.len - trailer_len ..];
    if (!knownMagic(t[8..])) return null;
    const len = std.mem.readInt(u64, t[0..8], .little);
    if (len > bytes.len - trailer_len) return null;
    const end = bytes.len - trailer_len;
    return .{ .start = end - @as(usize, @intCast(len)), .end = end };
}

/// Read the payload of the running executable. Caller owns the result.
pub fn extractSelf(gpa: std.mem.Allocator, argv0: []const u8) !?[]u8 {
    const path = try sys.selfPath(gpa, argv0);
    defer gpa.free(path);
    const fd = try sys.open(gpa, path, .read, 0);
    defer sys.close(fd);

    const size: usize = @intCast((try sys.fstat(fd)).size);
    if (size < trailer_len) return null;
    var t: [trailer_len]u8 = undefined;
    if (try sys.preadAll(fd, &t, size - trailer_len) != trailer_len) return null;
    if (!knownMagic(t[8..])) return null;
    const len: usize = @intCast(std.mem.readInt(u64, t[0..8], .little));
    if (len > size - trailer_len) return null;

    const buf = try gpa.alloc(u8, len);
    const read = sys.preadAll(fd, buf, size - trailer_len - len) catch |err| {
        gpa.free(buf);
        return err;
    };
    if (read != len) {
        gpa.free(buf);
        return error.Truncated;
    }
    if (std.mem.eql(u8, t[8..], magic)) return buf;
    // Freed once, also when decompress fails (an errdefer as well freed it twice).
    defer gpa.free(buf);
    return try decompress(gpa, buf);
}

/// Payloads smaller than this are stored uncompressed (`magic`), skipping
/// decompression on startup for tiny programs.
const min_compress_len = 2048;

/// Write `runtime` (without any old payload) plus `bytecode` to `out_path`.
pub fn pack(gpa: std.mem.Allocator, runtime: []const u8, bytecode: []const u8, out_path: []const u8) !void {
    const base = if (find(runtime)) |r| runtime[0..r.start] else runtime;
    const compressed: ?[]u8 = if (bytecode.len >= min_compress_len) try compress(gpa, bytecode) else null;
    defer if (compressed) |c| gpa.free(c);
    const use_compressed = if (compressed) |c| c.len < bytecode.len else false;
    const data = if (use_compressed) compressed.? else bytecode;
    const tag = if (use_compressed) magic_lz4 else magic;

    var tail: [trailer_len]u8 = undefined;
    std.mem.writeInt(u64, tail[0..8], data.len, .little);
    @memcpy(tail[8..], tag);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, base.len + data.len + trailer_len);
    out.appendSliceAssumeCapacity(base);
    out.appendSliceAssumeCapacity(data);
    out.appendSliceAssumeCapacity(&tail);

    const fd = try sys.open(gpa, out_path, .write_truncate, 0o777);
    defer sys.close(fd);
    try sys.writeAll(fd, out.items);
}

test "find trailer" {
    var buf: [40]u8 = undefined;
    @memset(&buf, 0);
    const payload = "abc";
    const start = 10;
    @memcpy(buf[start..][0..3], payload);
    std.mem.writeInt(u64, buf[start + 3 ..][0..8], 3, .little);
    @memcpy(buf[start + 11 ..][0..8], magic);
    const r = find(buf[0 .. start + 3 + trailer_len]).?;
    try std.testing.expectEqualStrings(payload, buf[r.start..r.end]);
    try std.testing.expect(find(buf[0..start]) == null);
}

test "compress and decompress give the bytecode back" {
    const gpa = std.testing.allocator;
    var bytecode: [100_000]u8 = undefined;
    for (&bytecode, 0..) |*b, i| b.* = @truncate(i * 7 / 13);
    const packed_bytes = try compress(gpa, &bytecode);
    defer gpa.free(packed_bytes);
    try std.testing.expect(packed_bytes.len < bytecode.len / 2);
    const back = try decompress(gpa, packed_bytes);
    defer gpa.free(back);
    try std.testing.expectEqualSlices(u8, &bytecode, back);
    const empty = try compress(gpa, "");
    defer gpa.free(empty);
    const nothing = try decompress(gpa, empty);
    defer gpa.free(nothing);
    try std.testing.expectEqual(@as(usize, 0), nothing.len);
    try std.testing.expectError(error.Damaged, decompress(gpa, packed_bytes[0 .. packed_bytes.len / 2]));
}

test "a damaged payload is error.Damaged" {
    const gpa = std.testing.allocator;
    var bytecode: [10_000]u8 = undefined;
    for (&bytecode, 0..) |*b, i| b.* = @truncate(i * 31 / 7);
    const good = try compress(gpa, &bytecode);
    defer gpa.free(good);
    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    // Each byte after the length in turn: the block does not decode, or the
    // checksum differs. None may crash.
    var i: usize = 8;
    while (i < bad.len) : (i += 1) {
        bad[i] ^= 0x5a;
        if (decompress(gpa, bad)) |back| {
            gpa.free(back);
            std.debug.print("byte {d} of {d}\n", .{ i, bad.len });
            return error.TestUnexpectedResult;
        } else |err| try std.testing.expectEqual(error.Damaged, err);
        bad[i] ^= 0x5a;
    }
    // A damaged length asks for no huge allocation.
    @memset(bad[0..8], 0xff);
    try std.testing.expectError(error.Damaged, decompress(gpa, bad));
    std.mem.writeInt(u64, bad[0..8], bytecode.len + 1, .little);
    try std.testing.expectError(error.Damaged, decompress(gpa, bad));
}
