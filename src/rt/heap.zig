//! The heap of the runtime and its collector.
//!
//! Objects are in one run of memory, one after the other. A block is an object
//! or a free block. Both start with a header (see layout.zig), so a walk from
//! the start of the heap finds every block.
//!
//! The collector is a mark and sweep collector. It never moves an object.
//!   - The roots are the stack of the thread that runs (the registers of the
//!     VM, up to the top that the caller gives),
//!     the ranges of linear memory that were added with `addRoot`, and the
//!     variables of the runtime that were added with `addVarRoot`. While
//!     runtime code waits for program code that it called (`native_scan`), the
//!     native stack is a root too, and a word in it can point into an object.
//!   - A word of a root is the address of an object only if the bitmap of
//!     starts says so. This makes it safe to read stale slots of a frame.
//!   - The collector runs only when the caller asks for it: at the start of a
//!     function and at `recur`, where all the live values are in frames.
//!     Allocation only sets `gc_pending`. So native code can hold objects in
//!     Zig variables while it allocates.
//!   - A block that is free gets joined to the free blocks next to it. The free
//!     lists are made again at each sweep.
const std = @import("std");
const L = @import("layout.zig");
const memory = @import("memory.zig");

extern fn host_fatal(ptr: [*]const u8, len: usize) void;
/// The most that the heap may have, in bytes. The host decides (see vmhost.zig).
extern fn host_heap_limit() u64;

pub fn fatal(message: []const u8) noreturn {
    host_fatal(message.ptr, message.len);
    unreachable;
}

pub const Cells = extern struct {
    sp: u32 = 0,
    limit: u32 = 0,
    argc: u32 = 0,
    gc_pending: u32 = 0,
};
var cells_storage: Cells = .{};
pub var cells: *Cells = &cells_storage;

extern fn host_memory_size() u32;
extern fn host_memory_grow(pages: u32) i32;

/// The size of the heap is at most this. The bitmap of the starts of objects is sized for it, one
/// bit for each 8 bytes, and the memory for it is only used as the heap grows.
var max_heap: usize = 128 << 20;
const min_heap_limit: usize = 16 << 20;
const max_heap_limit: usize = 3 << 30;
const mark_stack_bytes: usize = 512 << 10;
/// Blocks of up to this many words have a list for each size.
const max_class = 64;

var ready = false;
var heap_base: usize = 0;
var heap_top: usize = 0;
/// Highest address `heap_top` has reached; bytes at or above it are untouched zeros.
var heap_high: usize = 0;
var heap_end: usize = 0;
/// `min(heap_end, heap_base + max_heap)`: upper bound for tail bump allocation.
var heap_limit: usize = 0;
var bitmap: [*]u8 = undefined;
var mark_stack: [*]u32 = undefined;
var mark_len: usize = 0;
var mark_overflow = false;

var small_free: [max_class + 1]u32 = std.mem.zeroes([max_class + 1]u32);
var large_free: u32 = 0;
/// Bit `n - 1` is set when the list of blocks of `n` words has a block.
var small_mask: u64 = 0;

/// The largest free run after a sweep. Objects are cut from its start, one
/// after the other, which is faster than the free lists. It is closed (made
/// a free block again) before each collection.
var bump_ptr: usize = 0;
var bump_end: usize = 0;
/// Where the run started, and where the objects start that have no bit in
/// the bitmap yet. The bits of the objects that are cut from the run are set
/// at the start of a collection, which is cheaper than one by one.
var region_start: usize = 0;
var bits_from: usize = 0;
/// When the pointer goes past this, the heap has grown by the threshold.
var bump_trigger: usize = 0;
var best_start: usize = 0;
var best_len: usize = 0;

const default_threshold: usize = 8 << 20;

fn defaultThreshold() usize {
    return @min(default_threshold, max_heap / 4);
}

/// More than 0 while runtime code waits for program code that it called (ADR
/// 0023). The collector then also reads the native stack, from where it is
/// to `native_hi`, because the Zig variables of that code hold objects that no
/// register of the VM holds.
pub var native_scan: u32 = 0;
/// The top of the native stack of the outermost run of the VM (0 when none runs).
pub var native_hi: usize = 0;
extern fn clozy_spill_and_call(f: *const fn (?*anyopaque) callconv(.c) void, context: ?*anyopaque) void;
pub var bytes_since_gc: usize = 0;
pub var threshold: usize = default_threshold;
pub var min_threshold: usize = default_threshold;
/// Set by a program that asks for a threshold: it stays as it is.
pub var fixed_threshold = false;
pub var live_bytes: usize = 0;
pub var collections: usize = 0;

const Range = struct { ptr: usize, words: usize };
var roots: [16]Range = undefined;
var root_count: usize = 0;
/// Variables of the runtime, which are not in linear memory.
var var_roots: [16][]const u64 = undefined;
var var_root_count: usize = 0;

pub var stack_base: usize = 0;

/// Called by the collector to mark roots that the heap does not know: the
/// threads that are not running.
pub var root_hook: ?*const fn () void = null;

fn align8(n: usize) usize {
    return (n + 7) & ~@as(usize, 7);
}

fn word(addr: usize) *u64 {
    return @ptrCast(@alignCast(memory.ptr(addr)));
}

pub fn header(addr: usize) u64 {
    return word(addr).*;
}

fn grow(to: usize) void {
    const pages_have = host_memory_size();
    const pages_need = (to + 65535) / 65536;
    if (pages_need > pages_have and host_memory_grow(@intCast(pages_need - pages_have)) < 0) fatal("OutOfMemory");
    memory.size = @as(usize, host_memory_size()) * 65536;
    heap_end = memory.size;
    heap_limit = @min(heap_end, heap_base + max_heap);
}

/// The size of the bitmap for a heap of `max` bytes: one bit for each word,
/// rounded up to whole words so that the mark stack and the heap base stay
/// aligned to 8 bytes.
pub fn bitmapBytes(max: usize) usize {
    return align8((max + 63) / 64);
}

fn setup() void {
    ready = true;
    max_heap = std.math.clamp(@as(usize, @intCast(@min(host_heap_limit(), max_heap_limit))), min_heap_limit, max_heap_limit);
    if (!fixed_threshold) {
        min_threshold = defaultThreshold();
        threshold = @max(min_threshold, live_bytes);
    }
    const bitmap_bytes = bitmapBytes(max_heap);
    // The cells, the bitmap and the mark stack come after what the memory has
    // already (the host keeps the start of the region).
    cells = @ptrCast(@alignCast(memory.ptr(memory.size)));
    const bitmap_at = memory.size + 4096;
    const mark_at = bitmap_at + bitmap_bytes;
    heap_base = mark_at + mark_stack_bytes;
    grow(heap_base + (64 << 10));
    bitmap = @ptrCast(memory.ptr(bitmap_at));
    mark_stack = @ptrCast(@alignCast(memory.ptr(mark_at)));
    heap_top = heap_base;
    heap_high = heap_base;
}

fn startBit(addr: usize) bool {
    const i = (addr - heap_base) >> 3;
    return bitmap[i >> 3] & (@as(u8, 1) << @intCast(i & 7)) != 0;
}

fn setStart(addr: usize) void {
    const i = (addr - heap_base) >> 3;
    bitmap[i >> 3] |= @as(u8, 1) << @intCast(i & 7);
}

fn clearStart(addr: usize) void {
    const i = (addr - heap_base) >> 3;
    bitmap[i >> 3] &= ~(@as(u8, 1) << @intCast(i & 7));
}

fn blockWords(h: u64) usize {
    return @as(usize, @intCast(h >> 32)) + 1;
}

// Free blocks

fn pushFree(addr: usize, total: usize) void {
    word(addr).* = L.header(L.Kind.free, total - 1);
    if (total <= max_class) {
        word(addr + 8).* = small_free[total];
        small_free[total] = @intCast(addr);
        small_mask |= @as(u64, 1) << @intCast(total - 1);
    } else {
        word(addr + 8).* = large_free;
        large_free = @intCast(addr);
    }
}

/// Takes `total` words from a free block, or gives 0.
fn takeFree(total: usize) usize {
    if (total <= max_class) {
        const exact = small_free[total];
        if (exact != 0) {
            small_free[total] = @intCast(word(exact + 8).*);
            if (small_free[total] == 0) small_mask &= ~(@as(u64, 1) << @intCast(total - 1));
            return exact;
        }
        // The smallest block that is at least two words larger.
        const larger = if (total + 1 < 64) small_mask & (~@as(u64, 0) << @intCast(total + 1)) else 0;
        if (larger != 0) {
            const t: usize = @as(usize, @ctz(larger)) + 1;
            const at = small_free[t];
            small_free[t] = @intCast(word(at + 8).*);
            if (small_free[t] == 0) small_mask &= ~(@as(u64, 1) << @intCast(t - 1));
            pushFree(at + total * 8, t - total);
            return at;
        }
    }
    var prev: usize = 0;
    var at: usize = large_free;
    while (at != 0) : ({
        prev = at;
        at = @intCast(word(at + 8).*);
    }) {
        const have = blockWords(header(at));
        if (have != total and have < total + 2) continue;
        const next: u32 = @intCast(word(at + 8).*);
        if (prev == 0) large_free = next else word(prev + 8).* = next;
        if (have > total) pushFree(at + total * 8, have - total);
        return at;
    }
    return 0;
}

/// A new object with `words` words after its header. All of them are 0.
pub fn alloc(kind: u8, words_: usize) usize {
    return allocZ(kind, words_, true);
}

/// Like `alloc`. With `zero` false the words are not set: the caller sets all of them.
pub inline fn allocZ(kind: u8, words_: usize, comptime zero: bool) usize {
    // The header has 32 bits for the words, and the size in bytes must not wrap.
    if (words_ > std.math.maxInt(u32)) fatal("OutOfMemory");
    const words = if (words_ == 0) 1 else words_;
    const size = (words + 1) * 8;
    const here = bump_ptr;
    // The rest of the run must be nothing, or at least two words.
    if (here + size <= bump_end and (bump_end - here == size or bump_end - here >= size + 16)) {
        bump_ptr = here + size;
        if (zero) @memset(memory.ptr(here)[0..size], 0);
        word(here).* = @as(u64, kind) | (@as(u64, words) << 32);
        if (bump_ptr >= bump_trigger) cells.gc_pending = 1;
        return here;
    }
    if (bump_end == 0 and small_mask == 0 and large_free == 0) {
        const top = heap_top;
        if (size <= heap_limit - top) {
            heap_top = top + size;
            if (zero and top < heap_high) {
                @memset(memory.ptr(top)[0..@min(size, heap_high - top)], 0);
            }
            if (heap_top > heap_high) heap_high = heap_top;
            word(top).* = @as(u64, kind) | (@as(u64, words) << 32);
            setStart(top);
            bytes_since_gc += size;
            if (bytes_since_gc > threshold) cells.gc_pending = 1;
            return top;
        }
    }
    return allocSlow(kind, words, zero);
}

fn allocSlow(kind: u8, words: usize, comptime zero: bool) usize {
    if (!ready) setup();
    const total = words + 1;
    // Count what was cut from the run until now.
    if (bump_end > 0) {
        bytes_since_gc += bump_ptr - region_start;
        region_start = bump_ptr;
        bump_trigger = if (threshold > bytes_since_gc) bump_ptr + (threshold - bytes_since_gc) else bump_ptr;
    }
    const at = if (small_mask != 0 or large_free != 0) takeFree(total) else 0;
    const addr = if (at != 0) blk: {
        if (zero) @memset(memory.ptr(at)[0 .. total * 8], 0);
        break :blk at;
    } else blk: {
        const top = heap_top;
        const size_bytes = total * 8;
        if (top + size_bytes > heap_base + max_heap) fatal("OutOfMemory");
        if (top + size_bytes > heap_end) grow(top + size_bytes + (256 << 10));
        heap_top = top + size_bytes;
        // Fresh pages of the region (mmap) are already zero; only clear
        // bytes that were previously used before a sweep lowered heap_top.
        if (zero and top < heap_high) {
            @memset(memory.ptr(top)[0..@min(size_bytes, heap_high - top)], 0);
        }
        if (heap_top > heap_high) heap_high = heap_top;
        break :blk top;
    };
    word(addr).* = L.header(kind, words);
    setStart(addr);
    bytes_since_gc += total * 8;
    if (bytes_since_gc > threshold) cells.gc_pending = 1;
    return addr;
}

/// Give the objects that were cut from the run a bit in the bitmap.
fn setRunBits() void {
    var at = bits_from;
    while (at < bump_ptr) {
        setStart(at);
        at += blockWords(word(at).*) * 8;
    }
    bits_from = bump_ptr;
}

/// Set up the heap if it is not set up yet. In the native runtime, `cells` is
/// in linear memory only after this.
pub fn init() void {
    if (!ready) setup();
}

/// Memory that is never freed. It is not scanned. Gives the address after the header.
pub fn allocPermanent(bytes: usize) usize {
    if (!ready) setup();
    const total = (align8(bytes) / 8 + 1);
    const size = @max(total, 2);
    const size_bytes = size * 8;
    const free = takeFree(size);
    const at = if (free != 0) blk: {
        @memset(memory.ptr(free)[0..size_bytes], 0);
        break :blk free;
    } else blk: {
        const top = heap_top;
        if (top + size_bytes > heap_base + max_heap) fatal("OutOfMemory");
        if (top + size_bytes > heap_end) grow(top + size_bytes + (256 << 10));
        heap_top = top + size_bytes;
        // Fresh pages of the region (mmap) are still zero; only clear
        // bytes that were previously used before a sweep lowered heap_top.
        if (top < heap_high) {
            @memset(memory.ptr(top)[0..@min(size_bytes, heap_high - top)], 0);
        }
        if (heap_top > heap_high) heap_high = heap_top;
        break :blk top;
    };
    word(at).* = L.header(L.Kind.permanent, size - 1);
    return at + 8;
}

/// Set the size of what the program may allocate between two collections.
pub fn setThreshold(n: usize) void {
    fixed_threshold = true;
    min_threshold = n;
    threshold = n;
    if (bump_end > 0) {
        bytes_since_gc += bump_ptr - region_start;
        region_start = bump_ptr;
        bump_trigger = if (n > bytes_since_gc) bump_ptr + (n - bytes_since_gc) else bump_ptr;
    }
    if (bytes_since_gc > threshold) cells.gc_pending = 1;
}

/// Restore the default threshold (tests share one heap).
pub fn resetThreshold() void {
    fixed_threshold = false;
    min_threshold = defaultThreshold();
    threshold = @max(min_threshold, live_bytes);
    if (bump_end > 0) {
        bytes_since_gc += bump_ptr - region_start;
        region_start = bump_ptr;
        bump_trigger = if (threshold > bytes_since_gc) bump_ptr + (threshold - bytes_since_gc) else bump_ptr;
    }
    cells.gc_pending = if (bytes_since_gc > threshold) 1 else 0;
}

/// A root of `words` values at the offset `ptr` of linear memory.
pub fn addRoot(ptr: usize, words: usize) void {
    if (root_count == roots.len) fatal("TooManyRoots");
    roots[root_count] = .{ .ptr = ptr, .words = words };
    root_count += 1;
}

pub fn setRoot(index: usize, ptr: usize, words: usize) void {
    roots[index] = .{ .ptr = ptr, .words = words };
}

/// A root that is a variable of the runtime, such as a global that holds a value.
pub fn addVarRoot(values: []const u64) void {
    if (var_root_count == var_roots.len) fatal("TooManyRoots");
    var_roots[var_root_count] = values;
    var_root_count += 1;
}

pub fn rootCount() usize {
    return root_count;
}

// Marking

pub fn markValue(v: u64) void {
    if (v & 7 != 0 or v < heap_base or v >= heap_top) return;
    const addr: usize = @intCast(v);
    if (!startBit(addr)) return;
    const h = word(addr).*;
    if (h & 0x100 != 0) return;
    word(addr).* = h | 0x100;
    if (!L.scans(@intCast(h & 0xff))) return;
    if (mark_len == mark_stack_bytes / 4) {
        mark_overflow = true;
        return;
    }
    mark_stack[mark_len] = @intCast(addr);
    mark_len += 1;
}

/// Mark the object that has the word raw, or that has the address raw inside it.
/// A word of the native stack can be a pointer into an object, because the
/// compiler may keep only that. The pointer is an offset in linear memory or
/// a host address (`memory.base` plus an offset). Other words are not objects.
fn markNativeWord(raw: u64) void {
    var w = raw;
    if (w >= memory.base + heap_base and w < memory.base + heap_top) w -= memory.base;
    if (w < heap_base or w >= heap_top) return;
    // The nearest start bit at or before w.
    var i: usize = (@as(usize, @intCast(w)) - heap_base) >> 3;
    while (true) {
        const shift: u3 = @intCast(i & 7);
        const bits = bitmap[i >> 3] & (@as(u8, 0xff) >> (7 - shift));
        if (bits != 0) {
            i = (i & ~@as(usize, 7)) | (7 - @clz(bits));
            break;
        }
        if (i < 8) return;
        i = (i & ~@as(usize, 7)) - 1;
    }
    const addr = heap_base + i * 8;
    const h = word(addr).*;
    if (h & 0xff == L.Kind.free or w >= addr + blockWords(h) * 8) return;
    markValue(addr);
}

fn scanNative(_: ?*anyopaque) callconv(.c) void {
    var marker: u64 = 0;
    const lo = @intFromPtr(&marker) & ~@as(usize, 7);
    std.mem.doNotOptimizeAway(&marker);
    var at = lo;
    while (at < native_hi) : (at += 8) markNativeWord(@as(*const u64, @ptrFromInt(at)).*);
}

fn scanObject(addr: usize) void {
    const n = blockWords(word(addr).*) - 1;
    var i: usize = 0;
    while (i < n) : (i += 1) markValue(word(addr + 8 + 8 * i).*);
}

pub fn markRange(ptr: usize, words: usize) void {
    var i: usize = 0;
    while (i < words) : (i += 1) markValue(word(ptr + 8 * i).*);
}

fn drain() void {
    while (true) {
        while (mark_len > 0) {
            mark_len -= 1;
            scanObject(mark_stack[mark_len]);
        }
        if (!mark_overflow) return;
        // The stack was full. Look at every marked object again.
        mark_overflow = false;
        var at = heap_base;
        while (at < heap_top) {
            const h = word(at).*;
            if (h & 0x100 != 0 and L.scans(@intCast(h & 0xff))) scanObject(at);
            at += blockWords(h) * 8;
        }
    }
}

/// Collect. `top` is the end of the part of the stack that is in use.
pub fn collect(top: usize) void {
    if (!ready) return;
    if (bump_end > 0) {
        bytes_since_gc += bump_ptr - region_start;
        setRunBits();
    }
    closeBump();
    mark_len = 0;
    mark_overflow = false;
    if (stack_base != 0 and top > stack_base) markRange(stack_base, (top - stack_base) / 8);
    for (roots[0..root_count]) |r| markRange(r.ptr, r.words);
    for (var_roots[0..var_root_count]) |values| for (values) |x| markValue(x);
    if (root_hook) |hook| hook();
    if (native_scan != 0 and native_hi != 0) clozy_spill_and_call(&scanNative, null);
    drain();
    sweep();
    collections += 1;
    bytes_since_gc = 0;
    threshold = if (fixed_threshold) min_threshold else @max(min_threshold, live_bytes);
    if (bump_end > 0) bump_trigger = bump_ptr + threshold;
    cells.gc_pending = 0;
}

/// The part of the run that is not used becomes a free block again.
fn closeBump() void {
    if (bump_end > bump_ptr) {
        const len = (bump_end - bump_ptr) / 8;
        word(bump_ptr).* = L.header(L.Kind.free, len - 1);
    }
    bump_ptr = 0;
    bump_end = 0;
}

/// A free run: the largest one becomes the run to cut objects from.
fn flushRun(start: usize, len: usize) void {
    if (len > best_len) {
        if (best_len > 0) pushFree(best_start, best_len);
        best_start = start;
        best_len = len;
    } else {
        pushFree(start, len);
    }
}

fn sweep() void {
    best_len = 0;
    small_free = std.mem.zeroes([max_class + 1]u32);
    small_mask = 0;
    large_free = 0;
    var live: usize = 0;
    var run_start: usize = 0;
    var run_len: usize = 0; // in words
    var at = heap_base;
    while (at < heap_top) {
        const h = word(at).*;
        const size = blockWords(h);
        const kind: u8 = @intCast(h & 0xff);
        const keep = kind == L.Kind.permanent or (kind != L.Kind.free and h & 0x100 != 0);
        if (keep) {
            if (kind != L.Kind.permanent) word(at).* = h & ~@as(u64, 0x100);
            if (kind != L.Kind.permanent) live += size * 8;
            if (run_len > 0) {
                flushRun(run_start, run_len);
                run_len = 0;
            }
        } else {
            if (kind != L.Kind.free) clearStart(at);
            if (run_len == 0) run_start = at;
            run_len += size;
        }
        at += size * 8;
    }
    if (run_len > 0) {
        // The last blocks are free: give the memory back to the end of the heap.
        heap_top = run_start;
    }
    if (best_len >= 64) {
        bump_ptr = best_start;
        bump_end = best_start + best_len * 8;
        region_start = best_start;
        bits_from = best_start;
        bump_trigger = if (threshold > 0) best_start + threshold else best_start;
    } else if (best_len > 0) {
        pushFree(best_start, best_len);
    }
    live_bytes = live;
}

/// The number of bytes in objects that are in use, after the last collection,
/// and the number of collections. For tests.
pub fn stats() struct { live: usize, collections: usize, heap: usize } {
    return .{ .live = live_bytes, .collections = collections, .heap = heap_top - heap_base };
}
