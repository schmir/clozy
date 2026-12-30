//! Green threads and channels.
//!
//! All threads run on one OS thread. Each thread has its own stack in linear
//! memory, where the VM keeps its registers (ADR 0001, ADR 0004). The VM asks this
//! file which thread runs next (`pick`), and it leaves the code of a thread
//! that has to wait. This file keeps the state of the threads and the
//! channels. The runtime itself never suspends, because it is not able to.
//!
//! An instruction that can make the thread wait (`take!`, `put!`, `yield`)
//! calls a `*_try` function here. If that gives 0, the thread is marked as
//! waiting, and the VM runs the instruction again when the thread goes on.
//! The thread that ends the wait does the work for the waiting thread and
//! stores the result in `completed` and `received`. The next `*_try` call of
//! the waiting thread gives that result.
const std = @import("std");
const L = @import("layout.zig");
const heap = @import("heap.zig");
const v = @import("val.zig");
const seq = @import("seq.zig");
const err = @import("err.zig");
const ops = @import("ops.zig");
const Value = v.Value;
const nil = v.nil;
const memory = @import("memory.zig");

pub const max_threads = 1024;
const main_stack: usize = 1 << 20;
const thread_stack: usize = 64 << 10;

const State = enum(u8) { free, runnable, running, blocked };

/// What a blocked thread waits for, besides a channel.
const Wait = enum(u8) { none, sleep, fd };

extern fn host_write(fd: i32, ptr: u32, len: u32) i32;
extern fn host_wait_native(timeout: i32, ptr: [*]u8, n: u32) i32;
extern fn host_read_native(fd: i32, ptr: [*]u8, cap: u32) i32;
extern fn host_now() i64;

const PollEntry = extern struct { fd: i32, events: i32, revents: i32 };
const poll_read: i32 = 1;
const poll_write: i32 = 2;

const Thread = struct {
    state: State = .free,
    /// The stack of the registers. It is kept when the thread ends, for the next thread in this place.
    base: usize = 0,
    size: usize = 0,
    /// The end of the part of the stack that is in use, when the thread is not running.
    top: usize = 0,
    /// The function that the thread runs, until it starts.
    fn_value: Value = 0,
    /// The channel that gets the value that the function returns.
    result: Value = 0,
    /// The value of a `put!` that waits.
    pending: Value = 0,
    received: Value = 0,
    completed: bool = false,
    yielded: bool = false,
    wait: Wait = .none,
    wait_fd: i32 = 0,
    wait_events: i32 = 0,
    /// For a sleep: the time to wake, in milliseconds on the clock of the host.
    deadline: i64 = 0,
    /// The text that a print still has to write, and how much is done.
    out_text: Value = 0,
    out_pos: usize = 0,
};

var threads: [max_threads]Thread = @splat(.{});
/// Number of thread slots used so far (always at least 1 for the main thread).
/// Avoids scanning or zeroing untouched BSS slots when few threads are used.
var high_thread: usize = 1;
var current: u32 = 0;
var queue: [max_threads]u16 = undefined;
var q_head: usize = 0;
var q_len: usize = 0;
/// The threads that wait for a time or a descriptor. pollWaiters looks at
/// the threads only when there is one, so a switch does not scan all of them.
/// Change `wait` only with setWait, which keeps this count.
var timed_waiters: usize = 0;
var main_done = false;
var main_result: Value = 0;
var started = false;

fn setWait(t: *Thread, w: Wait) void {
    if (t.wait != .none) timed_waiters -= 1;
    if (w != .none) timed_waiters += 1;
    t.wait = w;
}

fn push(id: u32) void {
    queue[(q_head + q_len) % max_threads] = @intCast(id);
    q_len += 1;
}

fn pop() u32 {
    const id = queue[q_head];
    q_head = (q_head + 1) % max_threads;
    q_len -= 1;
    return id;
}

fn markThreads() void {
    heap.markValue(main_result);
    for (threads[0..high_thread], 0..) |*t, i| {
        if (t.state == .free) continue;
        heap.markValue(t.fn_value);
        heap.markValue(t.result);
        heap.markValue(t.pending);
        heap.markValue(t.received);
        heap.markValue(t.out_text);
        // The running thread is marked by the collector, from the top that it gives.
        if (t.state != .running and t.base != 0 and t.top > t.base and i != current) {
            heap.markRange(t.base, (t.top - t.base) / 8);
        }
    }
}

fn ensureStack(id: u32) void {
    const t = &threads[id];
    if (t.base != 0) return;
    t.size = if (id == 0) main_stack else thread_stack;
    t.base = heap.allocPermanent(t.size);
    t.top = t.base;
}

fn start() void {
    if (started) return;
    started = true;
    heap.root_hook = &markThreads;
    threads[0].state = .runnable;
    push(0);
}

/// The stack of the main thread.
pub fn mainStack() usize {
    start();
    ensureStack(0);
    return threads[0].base;
}

pub fn setLimit(id: u32) void {
    const t = &threads[id];
    heap.stack_base = t.base;
    heap.cells.limit = @intCast(t.base + t.size - 4096);
    heap.cells.sp = @intCast(t.base);
}

var poll_entries: [max_threads]PollEntry = undefined;
var poll_ids: [max_threads]u16 = undefined;

/// Wake the threads whose wait is over. With `block`, wait until one is: for
/// input or output on a descriptor, or for a time.
fn pollWaiters(block: bool) void {
    if (timed_waiters == 0) return;
    var n: usize = 0;
    var any_sleeper = false;
    var next_deadline: i64 = 0;
    var now: i64 = 0;
    var have_now = false;
    for (threads[0..high_thread], 0..) |*t, id| {
        if (t.state != .blocked or t.wait == .none) continue;
        if (t.wait == .sleep) {
            if (!have_now) {
                now = host_now();
                have_now = true;
            }
            if (t.deadline <= now) {
                wake(@intCast(id), nil);
                continue;
            }
            if (!any_sleeper or t.deadline < next_deadline) next_deadline = t.deadline;
            any_sleeper = true;
        } else {
            poll_entries[n] = .{ .fd = t.wait_fd, .events = t.wait_events, .revents = 0 };
            poll_ids[n] = @intCast(id);
            n += 1;
        }
    }
    if (n == 0 and !any_sleeper) return;
    if (q_len > 0) {
        // Somebody can run: only look.
    }
    const timeout: i32 = if (!block or q_len > 0) 0 else if (any_sleeper) @intCast(@min(@max(next_deadline - now, 0), 1 << 30)) else -1;
    if (n == 0 and timeout == 0) return;
    _ = host_wait_native(timeout, @ptrCast(&poll_entries), @intCast(n));
    for (0..n) |i| {
        if (poll_entries[i].revents != 0) wake(poll_ids[i], v.true_);
    }
    if (any_sleeper) {
        now = host_now();
        for (threads[0..high_thread], 0..) |*t, id| {
            if (t.state == .blocked and t.wait == .sleep and t.deadline <= now) wake(@intCast(id), nil);
        }
    }
}

/// The next thread that runs, or -1 when the program has ended.
pub fn pick() i32 {
    start();
    if (main_done) return -1;
    while (true) {
        pollWaiters(true);
        if (q_len > 0) break;
        // Nobody can run, and nobody waits for a descriptor or a time.
        heap.fatal("Deadlock");
    }
    const id = pop();
    ensureStack(id);
    current = id;
    threads[id].state = .running;
    setLimit(id);
    return @intCast(id);
}

pub fn currentId() u32 {
    return current;
}

/// The thread is ready to run again, with the result of what it waited for.
fn wake(id: u32, result: Value) void {
    const t = &threads[id];
    setWait(t, .none);
    t.completed = true;
    t.received = result;
    t.pending = 0;
    t.state = .runnable;
    push(id);
}

/// The frame of the function that the new thread runs. Slot 0 has the function.
pub fn threadStart() usize {
    const t = &threads[current];
    v.word(t.base).* = t.fn_value;
    t.fn_value = 0;
    return t.base;
}

pub fn spawn(fp: usize, f: Value) u32 {
    threads[current].top = fp + 16;
    var id: u32 = 1;
    while (id < max_threads and threads[id].state != .free) id += 1;
    if (id == max_threads) err.fatal("TooManyThreads");
    if (id + 1 > high_thread) high_thread = id + 1;
    const t = &threads[id];
    t.fn_value = f;
    t.result = newChan(1);
    t.state = .runnable;
    t.completed = false;
    t.yielded = false;
    t.top = t.base;
    push(id);
    return id;
}

pub fn resultChan(id: u32) Value {
    return threads[id].result;
}

/// The function of the current thread has returned.
pub fn done(result: Value) void {
    const t = &threads[current];
    if (current == 0) {
        main_done = true;
        main_result = result;
        return;
    }
    const ch = t.result;
    if (popWaiter(ch, takers_word)) |taker| {
        wake(taker, result);
    } else if (count(ch) < capacity(ch)) {
        enqueue(ch, result);
    }
    close(ch);
    t.state = .free;
    t.result = 0;
    t.pending = 0;
    t.received = 0;
}

/// Run the main thread again, with a new function. The other threads are forgotten.
pub fn restart() void {
    start();
    for (threads[1..high_thread]) |*t| {
        t.state = .free;
        t.result = 0;
        t.pending = 0;
        t.received = 0;
        t.fn_value = 0;
        t.out_text = 0;
        setWait(t, .none);
    }
    const t = &threads[0];
    t.state = .runnable;
    t.top = t.base;
    t.completed = false;
    t.yielded = false;
    setWait(t, .none);
    t.out_text = 0;
    main_done = false;
    main_result = 0;
    // A new program reads standard input from where it is now.
    stdin_start = 0;
    stdin_len = 0;
    stdin_eof = false;
    stdin_pending = 0;
    stdin_pending_len = 0;
    stdin_pending_cap = 0;
    q_head = 0;
    q_len = 0;
    push(0);
}

pub fn mainResult() Value {
    return if (main_result == 0) nil else main_result;
}

/// For `yield`: the first call puts the thread at the end of the queue and says
/// that it must suspend. The next call says that it can go on.
pub fn yieldTry(fp: usize) Value {
    const t = &threads[current];
    t.top = fp + 8;
    if (t.yielded) {
        t.yielded = false;
        return nil;
    }
    t.yielded = true;
    t.state = .runnable;
    push(current);
    return 0;
}

fn number(x: Value) i64 {
    if (!v.isFixnum(x)) err.fatal("TypeMismatch");
    return v.unfix(x);
}

/// `sleep`: wait for some milliseconds.
pub fn sleepTry(fp: usize, ms: Value) Value {
    const t = &threads[current];
    t.top = fp + 16;
    if (takeCompleted()) |r| return r;
    const n = number(ms);
    if (n <= 0) return nil;
    setWait(t, .sleep);
    t.deadline = host_now() + n;
    t.state = .blocked;
    return 0;
}

/// `wait-fd`: wait until a descriptor can be read (events 1) or written (events 2).
pub fn waitFdTry(fp: usize, fd: Value, events: Value) Value {
    const t = &threads[current];
    t.top = fp + 24;
    if (takeCompleted()) |r| return r;
    // Check the arguments before setWait: an error after it would leave the thread waiting.
    const wait_fd = std.math.cast(i32, number(fd)) orelse err.fatal("TypeMismatch");
    const wait_events = std.math.cast(i32, number(events)) orelse err.fatal("TypeMismatch");
    setWait(t, .fd);
    t.wait_fd = wait_fd;
    t.wait_events = wait_events;
    t.state = .blocked;
    return 0;
}

// Standard input: the bytes in stdin_buf[stdin_start..stdin_len] are read but not used yet.
// A line is cut out in place. The unused bytes move to the front only when
// the buffer is full, so reading a line does not cost time in the size of the buffer.
//
// A line that is longer than the buffer goes, one buffer at a time, to a string
// in the heap (stdin_pending), which has room to grow. It is a root of the
// collector, because the thread can wait for more input while it is there.

var stdin_buf: [1 << 20]u8 = undefined;
var stdin_start: usize = 0;
var stdin_len: usize = 0;
var stdin_eof = false;
var stdin_pending: u64 = 0;
var stdin_pending_len: usize = 0;
var stdin_pending_cap: usize = 0;
var stdin_pending_rooted = false;

fn pendingBytes() []const u8 {
    if (stdin_pending == 0) return &.{};
    return memory.constPtr(@as(usize, @intCast(stdin_pending)) + 16)[0..stdin_pending_len];
}

/// Add bytes to the first part of a long line. The room doubles, so the cost of
/// a line is not more than linear in its length.
fn pendingAppend(bytes: []const u8) void {
    const need = stdin_pending_len + bytes.len;
    if (stdin_pending == 0 or need > stdin_pending_cap) {
        const words = (@max(need, stdin_pending_cap * 2, 2 << 20) + 7) / 8;
        const obj = v.newObjectRaw(v.Kind.string, 1 + words);
        v.set(obj, words, 0);
        const old = pendingBytes();
        @memcpy(memory.ptr(@as(usize, @intCast(obj)) + 16)[0..old.len], old);
        stdin_pending = obj;
        stdin_pending_cap = words * 8;
        if (!stdin_pending_rooted) {
            heap.addVarRoot((&stdin_pending)[0..1]);
            stdin_pending_rooted = true;
        }
    }
    const dst = memory.ptr(@as(usize, @intCast(stdin_pending)) + 16);
    @memcpy(dst[stdin_pending_len..need], bytes);
    stdin_pending_len = need;
    v.setNum(stdin_pending, 0, need);
}

/// The line: the first part that is in the heap, if any, and `rest`. With `strip`, a
/// "\r" before the end of line goes.
fn takeLine(rest: []const u8, strip: bool) Value {
    var first = pendingBytes();
    var last = rest;
    if (strip) {
        if (last.len > 0 and last[last.len - 1] == '\r') {
            last = last[0 .. last.len - 1];
        } else if (last.len == 0 and first.len > 0 and first[first.len - 1] == '\r') {
            first = first[0 .. first.len - 1];
        }
    }
    const line = v.newString2(first, last);
    stdin_pending = 0;
    stdin_pending_len = 0;
    stdin_pending_cap = 0;
    return line;
}

/// `read-line`: the next line of standard input, without its end of line, or nil at the end.
pub fn readLineTry(fp: usize) Value {
    const t = &threads[current];
    t.top = fp + 8;
    if (takeCompleted()) |_| {}
    while (true) {
        const data = stdin_buf[stdin_start..stdin_len];
        if (std.mem.indexOfScalar(u8, data, '\n')) |i| {
            stdin_start += i + 1;
            return takeLine(data[0..i], true);
        }
        if (stdin_eof) {
            stdin_start = stdin_len;
            if (data.len == 0 and stdin_pending == 0) return nil;
            return takeLine(data, false);
        }
        if (stdin_start == stdin_len) {
            stdin_start = 0;
            stdin_len = 0;
        } else if (stdin_len == stdin_buf.len) {
            if (stdin_start == 0) {
                pendingAppend(data);
                stdin_len = 0;
            } else {
                std.mem.copyForwards(u8, stdin_buf[0 .. stdin_len - stdin_start], stdin_buf[stdin_start..stdin_len]);
                stdin_len -= stdin_start;
                stdin_start = 0;
            }
        }
        const n = host_read_native(0, @ptrCast(&stdin_buf[stdin_len]), @intCast(stdin_buf.len - stdin_len));
        if (n < 0) {
            setWait(t, .fd);
            t.wait_fd = 0;
            t.wait_events = poll_read;
            t.state = .blocked;
            return 0;
        }
        if (n == 0) stdin_eof = true else stdin_len += @intCast(n);
    }
}

const write_chunk = 512;

/// `print` and the others. `mode`: 1 adds a new line, 2 writes to standard
/// error, 4 prints strings with quotes, 8 returns false without writing when
/// any argument has an Object/toString override (and returns true when done).
/// The text is made at the first call.
pub fn writeTry(fp: usize, mode: u32) Value {
    const t = &threads[current];
    t.top = fp + 8 + 8 * @as(usize, heap.cells.argc);
    if (takeCompleted()) |_| {}
    if (t.out_text == 0) {
        var args: [64]Value = undefined;
        const n = heap.cells.argc;
        if (n > args.len) err.fatal("ArityMismatch");
        for (0..n) |i| {
            const a = v.word(fp + 8 + 8 * i).*;
            if (mode & 8 != 0 and v.isKind(a, v.Kind.instance) and v.get(v.get(a, 0), 4) != nil and v.getNum(v.get(a, 0), 5) & L.Protocol.print == 0) return v.false_;
            args[i] = a;
        }
        var text = ops.renderToString(args[0..n], mode & 4 != 0, " ", false);
        if (mode & 1 != 0) {
            const nl = [_]Value{ text, v.newString("\n") };
            text = ops.renderToString(&nl, false, "", false);
        }
        t.out_text = text;
        t.out_pos = 0;
    }
    const fd: i32 = if (mode & 2 != 0) 2 else 1;
    const bytes = v.stringBytes(t.out_text);
    while (t.out_pos < bytes.len) {
        const len = @min(write_chunk, bytes.len - t.out_pos);
        const n = host_write(fd, @intCast(memory.offset(@intFromPtr(bytes.ptr)) + t.out_pos), @intCast(len));
        if (n < 0) {
            setWait(t, .fd);
            t.wait_fd = fd;
            t.wait_events = poll_write;
            t.state = .blocked;
            return 0;
        }
        t.out_pos += @intCast(n);
    }
    t.out_text = 0;
    return if (mode & 8 != 0) v.true_ else nil;
}

// Channels

const cap_word = 0;
const closed_word = 1;
const buffer_word = 2;
const head_word = 3;
const count_word = 4;
const takers_word = 5;
const putters_word = 6;

pub fn newChan(cap: usize) Value {
    const ch = v.newObject(v.Kind.chan, 7);
    v.setNum(ch, cap_word, cap);
    v.set(ch, closed_word, v.false_);
    v.set(ch, buffer_word, if (cap > 0) v.newObject(v.Kind.vnode, cap) else nil);
    v.setNum(ch, head_word, 0);
    v.setNum(ch, count_word, 0);
    v.set(ch, takers_word, nil);
    v.set(ch, putters_word, nil);
    return ch;
}

pub fn isChan(x: Value) bool {
    return v.isKind(x, v.Kind.chan);
}

fn capacity(ch: Value) usize {
    return v.getNum(ch, cap_word);
}

fn count(ch: Value) usize {
    return v.getNum(ch, count_word);
}

fn isClosed(ch: Value) bool {
    return v.get(ch, closed_word) == v.true_;
}

fn enqueue(ch: Value, x: Value) void {
    const cap = capacity(ch);
    const at = (v.getNum(ch, head_word) + count(ch)) % cap;
    v.set(v.get(ch, buffer_word), at, x);
    v.setNum(ch, count_word, count(ch) + 1);
}

fn dequeue(ch: Value) Value {
    const cap = capacity(ch);
    const head = v.getNum(ch, head_word);
    const buf = v.get(ch, buffer_word);
    const x = v.get(buf, head);
    v.set(buf, head, nil);
    v.setNum(ch, head_word, (head + 1) % cap);
    v.setNum(ch, count_word, count(ch) - 1);
    return x;
}

fn addWaiter(ch: Value, word: usize, id: u32) void {
    var ids: [max_threads]u32 = undefined;
    var n: usize = 0;
    var s = v.get(ch, word);
    while (s != nil) : (s = v.get(s, 1)) {
        ids[n] = @intCast(v.unfix(v.get(s, 0)));
        n += 1;
    }
    ids[n] = id;
    n += 1;
    var list = nil;
    while (n > 0) {
        n -= 1;
        list = seq.cons(v.fix(ids[n]), list);
    }
    v.set(ch, word, list);
}

fn popWaiter(ch: Value, word: usize) ?u32 {
    const list = v.get(ch, word);
    if (list == nil) return null;
    v.set(ch, word, v.get(list, 1));
    return @intCast(v.unfix(v.get(list, 0)));
}

fn hasWaiter(ch: Value, word: usize) bool {
    return v.get(ch, word) != nil;
}

pub fn close(ch: Value) void {
    if (isClosed(ch)) return;
    v.set(ch, closed_word, v.true_);
    while (popWaiter(ch, takers_word)) |t| wake(t, nil);
    while (popWaiter(ch, putters_word)) |t| wake(t, v.false_);
}

fn chanArg(x: Value) Value {
    if (!isChan(x)) err.fatal("TypeMismatch");
    return x;
}

fn takeCompleted() ?Value {
    const t = &threads[current];
    if (!t.completed) return null;
    t.completed = false;
    const r = t.received;
    t.received = 0;
    return r;
}

fn blockOn(word: usize, ch: Value) void {
    addWaiter(ch, word, current);
    threads[current].state = .blocked;
}

/// `take!`. Gives 0 when the thread has to wait.
pub fn takeTry(fp: usize, ch_: Value) Value {
    threads[current].top = fp + 16;
    if (takeCompleted()) |r| return r;
    const ch = chanArg(ch_);
    if (count(ch) > 0) {
        const x = dequeue(ch);
        // There is room now: a sender that waits can put its value.
        if (popWaiter(ch, putters_word)) |p| {
            enqueue(ch, threads[p].pending);
            wake(p, v.true_);
        }
        return x;
    }
    if (popWaiter(ch, putters_word)) |p| {
        const x = threads[p].pending;
        wake(p, v.true_);
        return x;
    }
    if (isClosed(ch)) return nil;
    blockOn(takers_word, ch);
    return 0;
}

/// `put!`. Gives 0 when the thread has to wait.
pub fn putTry(fp: usize, ch_: Value, x: Value) Value {
    threads[current].top = fp + 24;
    if (takeCompleted()) |r| return r;
    const ch = chanArg(ch_);
    if (isClosed(ch)) return v.false_;
    if (popWaiter(ch, takers_word)) |taker| {
        wake(taker, x);
        return v.true_;
    }
    if (count(ch) < capacity(ch)) {
        enqueue(ch, x);
        return v.true_;
    }
    threads[current].pending = x;
    blockOn(putters_word, ch);
    return 0;
}
