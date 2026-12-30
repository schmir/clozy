//! Programs in the core language, run on the VM: the code generator
//! (vmgen.zig), the VM (vm.zig) and the runtime together. The programs do not
//! go through the expander, so the core library is not there.
const std = @import("std");
const reader = @import("reader.zig");
const vm = @import("vm.zig");
const vmrun = @import("vmrun.zig");
const vmhost = @import("vmhost.zig");
const heap = @import("rt/heap.zig");
const prelude_names = @import("vmgen.zig").prelude_names;

var test_stdin: []const u8 = "";
var output_err: ?*[]const u8 = null;

/// Run a program. Gives the value of its last form, as a number, and what
/// it printed (when `output` is set). A throw that the program does not
/// catch is error.Uncaught.
fn run(src: []const u8, output: ?*[]const u8) ![]const u8 {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const forms = try reader.readAll(arena, src);
    try vmhost.init(.{ .args = &.{ "one", "two" } });
    // The host appends with its own allocator (vmhost.allocator).
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(vmhost.allocator);
    var err_out: std.ArrayList(u8) = .empty;
    defer err_out.deinit(vmhost.allocator);
    vmhost.capture = &out;
    vmhost.capture_err = &err_out;
    vmhost.setStdin(test_stdin);
    defer {
        vmhost.capture = null;
        vmhost.capture_err = null;
        heap.resetThreshold();
    }
    defer if (output_err) |o| {
        o.* = gpa.dupe(u8, err_out.items) catch "";
    };
    const m = try vmrun.Machine.create(gpa);
    defer m.destroy();
    const main_proto = m.compile(.{ .forms = forms }) orelse {
        std.debug.print("compile error: {s}\n", .{m.failureText()});
        return error.CompileFailed;
    };
    const result = switch (vm.runMain(&m.vm, main_proto, vm.nil)) {
        .value => |x| x,
        else => return error.Uncaught,
    };
    if (output) |o| o.* = try gpa.dupe(u8, out.items);
    return std.fmt.allocPrint(gpa, "{d}", .{@as(i64, @bitCast(result)) >> 1});
}

test "an uncaught exception ends the program with its value" {
    var out: []const u8 = "";
    try std.testing.expectError(error.Uncaught, run("(clojure.core/println 1) (clojure.core/throw [1 2]) (clojure.core/println 2)", &out));
}

fn expectInt(src: []const u8, expected: i64) !void {
    const got = try run(src, null);
    defer std.testing.allocator.free(got);
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&buf, "{d}", .{expected}), got);
}

test "integer operations in line, and their slow paths" {
    try expectOut(
        \\(defn e [f] (try (f) (catch e (:error e))))
        \\(clojure.core/println (clojure.core/* 6 -7) (clojure.core/* 2147483647 2147483647) (e (fn [] (clojure.core/* 2147483648 2147483648))) (clojure.core/* 0 4611686018427387903) (clojure.core/* -1 -4611686018427387903) (e (fn [] (clojure.core/* -1 -4611686018427387904))) (clojure.core/* 1.5 2))
        \\(clojure.core/println (clojure.core/quot 7 2) (clojure.core/quot -7 2) (clojure.core/rem -7 2) (clojure.core/rem 7 -2) (e (fn [] (clojure.core/quot 1 0))) (e (fn [] (clojure.core/rem 1 0))) (e (fn [] (clojure.core/quot -4611686018427387904 -1))) (clojure.core/quot 7.0 2))
        \\(clojure.core/println (clojure.core/bit-and 12 10) (clojure.core/bit-or 12 10) (clojure.core/bit-xor 12 10) (clojure.core/bit-and -1 5) (clojure.core/bit-xor -1 0) (e (fn [] (clojure.core/bit-and 1.0 1))))
        \\(clojure.core/println (clojure.core/bit-shift-left 1 61) (e (fn [] (clojure.core/bit-shift-left 1 62))) (clojure.core/bit-shift-left -1 62) (clojure.core/bit-shift-left 3 64) (clojure.core/bit-shift-left 0 63) (clojure.core/bit-shift-right -9 1) (clojure.core/bit-shift-right -9 63) (clojure.core/bit-shift-right 9 -1))
    , "-42 4611686014132420609 :Overflow 0 4611686018427387903 :Overflow 3.0\n" ++
        "3 -3 -1 1 :DivideByZero :DivideByZero :Overflow 3.0\n" ++
        "8 14 6 5 -1 :TypeMismatch\n" ++
        "2305843009213693952 :Overflow -4611686018427387904 3 0 -5 -1 0\n");
}

test "arithmetic and comparison" {
    try expectInt("(clojure.core/+ 1 2)", 3);
    try expectInt("(clojure.core/- 10 4)", 6);
    try expectInt("(clojure.core/* 6 7)", 42);
    try expectInt("(if (clojure.core/< 1 2) 10 20)", 10);
    try expectInt("(if (clojure.core/> 1 2) 10 20)", 20);
    try expectInt("(if (clojure.core/= 3 3) 1 2)", 1);
    try expectInt("(if (clojure.core/not (clojure.core/= 3 4)) 1 2)", 1);
    try expectInt("(clojure.core/+ (clojure.core/* 2 3) (clojure.core/- 10 (clojure.core/* 2 2)))", 12);
}

test "let and loop" {
    try expectInt("(let [a 5 b (clojure.core/* a 2)] (clojure.core/+ a b))", 15);
    try expectInt("(loop [i 0 sum 0] (if (clojure.core/< i 101) (recur (clojure.core/+ i 1) (clojure.core/+ sum i)) sum))", 5050);
    try expectInt("(loop [a 1 b 2 n 0] (if (clojure.core/< n 3) (recur b a (clojure.core/+ n 1)) (clojure.core/+ (clojure.core/* 10 a) b)))", 21);
}

test "functions and closures" {
    try expectInt("(defn sq [x] (clojure.core/* x x)) (sq 12)", 144);
    try expectInt("(defn fib [n] (if (clojure.core/< n 2) n (clojure.core/+ (fib (clojure.core/- n 1)) (fib (clojure.core/- n 2))))) (fib 20)", 6765);
    try expectInt("(defn add [a] (fn [b] (clojure.core/+ a b))) ((add 3) 4)", 7);
    try expectInt("(def k 10) (defn f [x] (clojure.core/+ x k)) (f 5)", 15);
    try expectInt("(defn count-to [n] (loop [i 0] (if (clojure.core/< i n) (recur (clojure.core/+ i 1)) i))) (count-to 100000)", 100000);
    try expectInt("(let [x 3 f (fn [y] (clojure.core/* x y))] (f 4))", 12);
    try expectInt("(defn adder [a] (fn [b] (fn [c] (clojure.core/+ a b c)))) (((adder 1) 2) 3)", 6);
    try expectInt("(clojure.core/+ 1 (clojure.core/quot 6 2))", 4);
}

test "closures made in a function" {
    try expectInt("(defn adder [a] (fn [b] (fn [c] (clojure.core/+ a b c)))) (((adder 1) 2) 3)", 6);
    try expectInt("(defn f [a] (fn [b] (clojure.core/println a b))) (f 1) 5", 5);
    var out: []const u8 = "";
    const got = try run("(defn f [a] (fn [b] (clojure.core/println a b))) ((f 1) 2)", &out);
    defer std.testing.allocator.free(got);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("1 2\n", out);
}

test "direct calls" {
    try expectInt("(defn fib [n] (if (clojure.core/< n 2) n (clojure.core/+ (fib (clojure.core/- n 1)) (fib (clojure.core/- n 2))))) (fib 15)", 610);
    // A call before the definition, and mutual recursion.
    try expectInt("(defn ev [n] (if (clojure.core/= n 0) 1 (od (clojure.core/- n 1)))) (defn od [n] (if (clojure.core/= n 0) 0 (ev (clojure.core/- n 1)))) (ev 10)", 1);
    // A name that is defined twice is not direct: the later one wins.
    try expectInt("(defn f [x] 1) (def g f) (defn f [x] 2) (clojure.core/+ (f 0) (g 0))", 3);
    // A local that has the name of a function hides it.
    try expectInt("(defn f [x] 1) (let [f (fn [x] 7)] (f 0))", 7);
    // The wrong number of arguments is an error that the runtime reports.
    try std.testing.expectError(error.Uncaught, run("(defn f [x] 1) (f 1 2)", null));
}

test "builtins and strings" {
    var out: []const u8 = "";
    const got = try run("(clojure.core/println \"hello\" 42 nil true) (clojure.core/println (clojure.core/+ 1 2 3))", &out);
    defer std.testing.allocator.free(got);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("hello 42 nil true\n6\n", out);
}

/// Run a program and compare what it prints.
fn expectOut(src: []const u8, expected: []const u8) !void {
    var out: []const u8 = "";
    const got = try run(src, &out);
    defer std.testing.allocator.free(got);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(expected, out);
}

test "literals and printing" {
    try expectOut("(clojure.core/println [1 2 3] {:a 1} :kw \"s\" nil true)", "[1 2 3] {:a 1} :kw s nil true\n");
    try expectOut("(clojure.core/prn [1 \"a\" :b] \"q\\\"x\")", "[1 \"a\" :b] \"q\\\"x\"\n");
    try expectOut("(clojure.core/println (clojure.core/list 1 2 3) (clojure.core/list) [])", "(1 2 3) () []\n");
    try expectOut("(clojure.core/println (clojure.core/str \"a\" 1 :b nil [1 2]) (clojure.core/pr-str \"x\" 2))", "a1:b[1 2] \"x\" 2\n");
}

test "vectors" {
    try expectInt("(clojure.core/count [1 2 3])", 3);
    try expectInt("(clojure.core/nth [10 20 30] 1)", 20);
    try expectInt("(clojure.core/get [10 20 30] 2)", 30);
    try expectOut("(clojure.core/println (clojure.core/conj [1] 2 3) (clojure.core/assoc [1 2 3] 1 9) (clojure.core/vec (clojure.core/list 4 5)))", "[1 2 3] [1 9 3] [4 5]\n");
    // Large vectors: the trie has several levels.
    try expectInt(
        \\(defn build [n] (loop [v [] i 0] (if (clojure.core/< i n) (recur (clojure.core/conj v i) (clojure.core/+ i 1)) v)))
        \\(def v (build 5000))
        \\(clojure.core/+ (clojure.core/count v) (clojure.core/nth v 4999) (clojure.core/nth v 0) (clojure.core/nth v 1024) (clojure.core/nth v 1056))
    , 5000 + 4999 + 0 + 1024 + 1056);
    try expectInt(
        \\(defn build [n] (loop [v [] i 0] (if (clojure.core/< i n) (recur (clojure.core/conj v i) (clojure.core/+ i 1)) v)))
        \\(def v (build 2000))
        \\(def w (clojure.core/assoc v 1500 -1))
        \\(clojure.core/+ (clojure.core/nth v 1500) (clojure.core/nth w 1500) (clojure.core/nth w 1499) (clojure.core/count w))
    , 1500 - 1 + 1499 + 2000);
    try expectInt(
        \\(defn build [n] (loop [v [] i 0] (if (clojure.core/< i n) (recur (clojure.core/conj v i) (clojure.core/+ i 1)) v)))
        \\(clojure.core/count (build 40000))
    , 40000);
    try expectInt("(clojure.core/nth (clojure.core/vec (clojure.core/list 5 6 7)) 2)", 7);
}

test "maps" {
    try expectInt("(clojure.core/get {:a 1 :b 2} :b)", 2);
    try expectInt("(clojure.core/get {:a 1} :zz 7)", 7);
    try expectInt("(clojure.core/count (clojure.core/assoc {:a 1} :b 2 :c 3))", 3);
    try expectInt("(clojure.core/count (clojure.core/dissoc {:a 1 :b 2} :a))", 1);
    try expectOut("(clojure.core/println (clojure.core/dissoc {:a 1} :a) (clojure.core/assoc nil :k 1) (clojure.core/contains? {:a nil} :a) (clojure.core/get {\"k\" 5} \"k\"))", "{} {:k 1} true 5\n");
    try expectInt(
        \\(defn fill [n] (loop [m {} i 0] (if (clojure.core/< i n) (recur (clojure.core/assoc m i (clojure.core/* i i)) (clojure.core/+ i 1)) m)))
        \\(def m (fill 3000))
        \\(clojure.core/+ (clojure.core/count m) (clojure.core/get m 0) (clojure.core/get m 55) (clojure.core/get m 2999))
    , 3000 + 0 + 55 * 55 + 2999 * 2999);
    try expectInt(
        \\(defn fill [n] (loop [m {} i 0] (if (clojure.core/< i n) (recur (clojure.core/assoc m i i) (clojure.core/+ i 1)) m)))
        \\(defn drop-evens [m n] (loop [m m i 0] (if (clojure.core/< i n) (recur (clojure.core/dissoc m i) (clojure.core/+ i 2)) m)))
        \\(def m (drop-evens (fill 1000) 1000))
        \\(clojure.core/+ (clojure.core/count m) (if (clojure.core/contains? m 4) 1000 0) (clojure.core/get m 5))
    , 500 + 5);
    try expectInt("(clojure.core/count (clojure.core/keys {:a 1 :b 2 :c 3}))", 3);
    try expectInt("(clojure.core/+ (clojure.core/first (clojure.core/vals {:a 9})) (clojure.core/first (clojure.core/keys {1 2})))", 10);
}

test "keywords, maps and vectors are functions" {
    try expectInt("(:a {:a 4})", 4);
    try expectInt("(:b {:a 4} 9)", 9);
    try expectInt("({:a 5} :a)", 5);
    try expectInt("([7 8 9] 2)", 9);
}

test "sequences" {
    try expectOut("(clojure.core/println (clojure.core/first [1 2]) (clojure.core/rest [1 2 3]) (clojure.core/next [1]) (clojure.core/cons 0 [1 2]) (clojure.core/seq []) (clojure.core/nth (clojure.core/list 1 2 3) 1) (clojure.core/nth [1 2 3] 2))", "1 (2 3) nil (0 1 2) nil 2 3\n");
    try expectOut("(clojure.core/println (clojure.core/seq \"abc\") (clojure.core/count \"héllo\") (clojure.core/subs \"hello\" 1 3) (clojure.core/empty? []) (clojure.core/empty? [1]))", "(a b c) 5 el true false\n");
    try expectOut("(clojure.core/println (clojure.core/= [1 2] [1 2]) (clojure.core/= [1 2] (clojure.core/list 1 2)) (clojure.core/= {:a 1 :b [2]} {:b [2] :a 1}) (clojure.core/= [1] [2]) (clojure.core/= \"a\" \"a\") (clojure.core/not (clojure.core/= 1 2)))", "true true true false true true\n");
}

test "the collector" {
    // Garbage is freed, and what the program still uses stays.
    try expectInt(
        \\(clojure.core/set-gc-threshold 20000)
        \\(def keep (loop [v [] i 0] (if (clojure.core/< i 300) (recur (clojure.core/conj v {:n i}) (clojure.core/+ i 1)) v)))
        \\(defn churn [n] (loop [i 0 acc nil] (if (clojure.core/< i n) (recur (clojure.core/+ i 1) [i i]) acc)))
        \\(churn 20000)
        \\(clojure.core/gc)
        \\(clojure.core/+ (if (clojure.core/> (clojure.core/gc-count) 3) 1000000 0) (if (clojure.core/< (clojure.core/live-bytes) 400000) 100000 0) (:n (clojure.core/nth keep 299)) (:n (clojure.core/nth keep 100)))
    , 1000000 + 100000 + 299 + 100);
    // Values that only live in frames of functions that are running.
    try expectInt(
        \\(clojure.core/set-gc-threshold 5000)
        \\(defn junk [n] (loop [i 0] (if (clojure.core/< i n) (do (clojure.core/vector i i i) (recur (clojure.core/+ i 1))) i)))
        \\(defn deep [n] (if (clojure.core/= n 0) (do (junk 3000) 0) (let [a [n n] b {:k n}] (clojure.core/+ (deep (clojure.core/- n 1)) (clojure.core/nth a 0) (:k b)))))
        \\(deep 50)
    , 2 * 1275);
    // Closures and captured values.
    try expectInt(
        \\(clojure.core/set-gc-threshold 5000)
        \\(defn junk [n] (loop [i 0] (if (clojure.core/< i n) (do [i] (recur (clojure.core/+ i 1))) i)))
        \\(defn make [a] (fn [b] (do (junk 2000) (clojure.core/+ (clojure.core/count a) b))))
        \\(def f (make [1 2 3 4]))
        \\(clojure.core/+ (f 1) (f 2))
    , 4 + 1 + 4 + 2);
}

test "the collector runs at every safe point" {
    // With a threshold of 1 byte, a collection starts at each function entry
    // and each recur. A value that is not in a frame would be lost.
    try expectInt(
        \\(clojure.core/set-gc-threshold 1)
        \\(defn build [n] (loop [v [] i 0] (if (clojure.core/< i n) (recur (clojure.core/conj v {:i i :s (clojure.core/str "k" i)}) (clojure.core/+ i 1)) v)))
        \\(defn sum [v] (loop [i 0 acc 0] (if (clojure.core/< i (clojure.core/count v)) (recur (clojure.core/+ i 1) (clojure.core/+ acc (:i (clojure.core/nth v i)))) acc)))
        \\(defn tree [d] (if (clojure.core/= d 0) [1] [(tree (clojure.core/- d 1)) (tree (clojure.core/- d 1)) {:d d}]))
        \\(defn size [t] (if (clojure.core/= (clojure.core/count t) 1) 1 (clojure.core/+ (size (clojure.core/nth t 0)) (size (clojure.core/nth t 1)) 1)))
        \\(defn adder [a] (fn [b] (let [x [a b]] (clojure.core/+ (clojure.core/nth x 0) (clojure.core/nth x 1) (clojure.core/count (clojure.core/str a b))))))
        \\(def data (build 150))
        \\(def m (loop [m {} i 0] (if (clojure.core/< i 100) (recur (clojure.core/assoc m (clojure.core/str "key" i) [i]) (clojure.core/+ i 1)) m)))
        \\(clojure.core/+ (sum data)
        \\   (size (tree 6))
        \\   (clojure.core/first (clojure.core/get m "key42"))
        \\   (clojure.core/count (clojure.core/keys m))
        \\   ((adder 3) 4)
        \\   (clojure.core/count (:s (clojure.core/nth data 149)))
        \\   (if (clojure.core/> (clojure.core/gc-count) 300) 100000 0))
    , 11175 + 127 + 42 + 100 + (3 + 4 + 2) + 4 + 100000);
}

test "try, catch, finally and throw" {
    try expectInt("(try (clojure.core/throw 5) (catch e (clojure.core/+ e 1)))", 6);
    try expectInt("(try 10 (catch e 99))", 10);
    try expectInt("(clojure.core/+ 1 (try (clojure.core/+ 1 (clojure.core/throw 41)) (catch e e)))", 42);
    try expectOut("(clojure.core/println (try (clojure.core/+ \"a\" 1) (catch e [(:type e) (:error e) (:message e)])))", "[:runtime-error :TypeMismatch TypeMismatch]\n");
    try expectOut("(clojure.core/println (try (clojure.core/nth [1 2] 5) (catch e (:error e))) (try (undefined-fn 1) (catch e (:error e))))", ":IndexOutOfBounds :UndefinedGlobal\n");
    try expectOut("(clojure.core/println (try ((fn [a] a)) (catch e (:error e))))", ":ArityMismatch\n");
    // The exception goes through functions that are running.
    try expectInt(
        \\(defn deep [n] (if (clojure.core/= n 0) (clojure.core/throw 7) (clojure.core/+ 1 (deep (clojure.core/- n 1)))))
        \\(try (deep 100) (catch e (clojure.core/* e 2)))
    , 14);
    // The cleanup runs once, in order, and the value is the value of the body.
    try expectOut(
        \\(clojure.core/println (try (do (clojure.core/println "body") 1) (finally (clojure.core/println "cleanup"))))
        \\(clojure.core/println (try (try (clojure.core/throw :x) (finally (clojure.core/println "inner cleanup"))) (catch e [:caught e])))
        \\(clojure.core/println (try (try (clojure.core/throw :a) (catch e (clojure.core/throw :b)) (finally (clojure.core/println "fin"))) (catch e e)))
    , "body\ncleanup\n1\ninner cleanup\n[:caught :x]\nfin\n:b\n");
    // A handler that throws again, nested handlers, and a loop in a body.
    try expectInt(
        \\(try (try (clojure.core/throw 1) (catch e (clojure.core/throw (clojure.core/+ e 10)))) (catch e (clojure.core/+ e 100)))
    , 111);
    try expectInt(
        \\(loop [i 0 acc 0] (if (clojure.core/< i 10) (recur (clojure.core/+ i 1) (clojure.core/+ acc (try (if (clojure.core/= (clojure.core/rem i 2) 1) (clojure.core/throw i) 0) (catch e e)))) acc))
    , 25);
}

test "many exceptions do not use up the stack of the runtime" {
    // The error is made deep in the runtime each time.
    try expectInt(
        \\(clojure.core/set-gc-threshold 100000)
        \\(loop [i 0 n 0] (if (clojure.core/< i 20000) (recur (clojure.core/+ i 1) (clojure.core/+ n (try (clojure.core/+ "a" 1) (catch e 1)))) n))
    , 20000);
}

test "threads and channels" {
    try expectInt("(clojure.core/take! (clojure.core/spawn (fn [] (clojure.core/+ 1 2))))", 3);
    // A rendezvous on an unbuffered channel, in both orders.
    try expectInt("(def c (clojure.core/chan)) (clojure.core/spawn (fn [] (clojure.core/put! c 42))) (clojure.core/take! c)", 42);
    try expectInt("(def c (clojure.core/chan)) (def r (clojure.core/spawn (fn [] (clojure.core/take! c)))) (clojure.core/put! c 7) (clojure.core/take! r)", 7);
    // A producer and a consumer with a buffered channel.
    try expectOut(
        \\(def numbers (clojure.core/chan 4))
        \\(clojure.core/spawn (fn []
        \\         (loop [i 1]
        \\           (if (clojure.core/< i 11)
        \\             (do (clojure.core/put! numbers (clojure.core/* i i)) (recur (clojure.core/+ i 1)))
        \\             (clojure.core/close! numbers)))))
        \\(clojure.core/println "squares:" (loop [acc []]
        \\                      (let [n (clojure.core/take! numbers)]
        \\                        (if (clojure.core/= n nil) acc (recur (clojure.core/conj acc n))))))
    , "squares: [1 4 9 16 25 36 49 64 81 100]\n");
    // Three workers, a channel of jobs and a channel of results.
    try expectInt(
        \\(def jobs (clojure.core/chan))
        \\(def results (clojure.core/chan))
        \\(defn worker [id]
        \\  (clojure.core/spawn (fn []
        \\           (loop []
        \\             (let [n (clojure.core/take! jobs)]
        \\               (if n
        \\                 (do (clojure.core/put! results [id (clojure.core/* n n)])
        \\                     (recur))))))))
        \\(worker 0) (worker 1) (worker 2)
        \\(clojure.core/spawn (fn []
        \\         (loop [i 1]
        \\           (if (clojure.core/< i 13)
        \\             (do (clojure.core/put! jobs i) (recur (clojure.core/+ i 1)))
        \\             (clojure.core/close! jobs)))))
        \\(loop [n 0 sum 0]
        \\  (if (clojure.core/< n 12)
        \\    (recur (clojure.core/+ n 1) (clojure.core/+ sum (clojure.core/nth (clojure.core/take! results) 1)))
        \\    sum))
    , 650);
    // yield gives the other threads a turn.
    try expectOut(
        \\(def log (clojure.core/chan 20))
        \\(defn ticker [tag]
        \\  (clojure.core/spawn (fn []
        \\           (loop [i 0]
        \\             (if (clojure.core/< i 3)
        \\               (do (clojure.core/put! log tag)
        \\                   (clojure.core/yield)
        \\                   (recur (clojure.core/+ i 1))))))))
        \\(def a (ticker :a))
        \\(def b (ticker :b))
        \\(clojure.core/take! a)
        \\(clojure.core/take! b)
        \\(clojure.core/close! log)
        \\(clojure.core/println (loop [acc []] (let [t (clojure.core/take! log)] (if (clojure.core/= t nil) acc (recur (clojure.core/conj acc t))))))
    , "[:a :b :a :b :a :b]\n");
    // A closed channel: put! gives false, take! gives nil, and waiting threads are woken.
    try expectOut(
        \\(def c (clojure.core/chan))
        \\(def r (clojure.core/spawn (fn [] (clojure.core/take! c))))
        \\(def w (clojure.core/spawn (fn [] (clojure.core/put! (clojure.core/chan) 1))))
        \\(clojure.core/yield)
        \\(clojure.core/close! c)
        \\(clojure.core/println (clojure.core/take! r) (clojure.core/put! c 1) (clojure.core/take! c) (clojure.core/chan? c) (clojure.core/chan? 1))
    , "nil false nil true false\n");
}

test "many threads" {
    try expectInt(
        \\(def results (clojure.core/chan 600))
        \\(loop [i 0] (if (clojure.core/< i 500) (do (clojure.core/spawn (fn [] (clojure.core/put! results (clojure.core/* i i)))) (recur (clojure.core/+ i 1)))))
        \\(loop [n 0 sum 0] (if (clojure.core/< n 500) (recur (clojure.core/+ n 1) (clojure.core/+ sum (clojure.core/take! results))) sum))
    , 41541750);
    // The stack of a thread is used again by the next thread.
    try expectInt(
        \\(loop [i 0 sum 0] (if (clojure.core/< i 3000) (recur (clojure.core/+ i 1) (clojure.core/+ sum (clojure.core/take! (clojure.core/spawn (fn [] i))))) sum))
    , 4498500);
}

test "exceptions in threads" {
    try expectOut(
        \\(def r (clojure.core/spawn (fn [] (try (clojure.core/throw :inside) (catch e [:caught e])))))
        \\(clojure.core/println (clojure.core/take! r))
        \\(def s (clojure.core/spawn (fn [] (try (do (clojure.core/yield) (clojure.core/+ "x" 1)) (catch e (:error e))))))
        \\(clojure.core/println (clojure.core/take! s))
    , "[:caught :inside]\n:TypeMismatch\n");
}

test "the collector with threads" {
    // Values that live only on the stack of a thread that waits.
    try expectInt(
        \\(clojure.core/set-gc-threshold 1)
        \\(def c (clojure.core/chan))
        \\(defn holder [n] (clojure.core/spawn (fn [] (let [v [n n] m {:n n}] (clojure.core/take! c) (clojure.core/+ (clojure.core/nth v 0) (:n m))))))
        \\(def hs [(holder 1) (holder 2) (holder 3)])
        \\(defn junk [n] (loop [i 0] (if (clojure.core/< i n) (do (clojure.core/vector i i) (recur (clojure.core/+ i 1))))))
        \\(clojure.core/yield)
        \\(junk 200)
        \\(clojure.core/put! c 1) (clojure.core/put! c 1) (clojure.core/put! c 1)
        \\(clojure.core/+ (clojure.core/take! (clojure.core/nth hs 0)) (clojure.core/take! (clojure.core/nth hs 1)) (clojure.core/take! (clojure.core/nth hs 2)) (if (clojure.core/> (clojure.core/gc-count) 100) 1000 0))
    , 2 + 4 + 6 + 1000);
}

test "files, the process and the environment" {
    try expectOut(
        \\(clojure.core/println (clojure.core/command-line-args) (clojure.core/string? (os/cwd)) (clojure.core/getenv "CLOZY_SURELY_NOT_SET") (os/name) (clojure.core/> (os/time) 1700000000000))
    , "[one two] true nil " ++ @tagName(@import("builtin").os.tag) ++ " true\n");
    try expectOut(
        \\(def dir (clojure.core/str "clozy-test-" (os/random-hex 10)))
        \\(os/mkdirs (clojure.core/str dir "/a/b"))
        \\(os/spit (clojure.core/str dir "/a/f.txt") "hello")
        \\(os/spit (clojure.core/str dir "/a/f.txt") " world" :append true)
        \\(os/spit (clojure.core/str dir "/a/g.txt") [1 2])
        \\(clojure.core/println (os/slurp (clojure.core/str dir "/a/f.txt")) (os/slurp (clojure.core/str dir "/a/g.txt")))
        \\(clojure.core/println (os/list-dir (clojure.core/str dir "/a")) (:type (os/stat (clojure.core/str dir "/a/b"))) (:size (os/stat (clojure.core/str dir "/a/f.txt"))))
        \\(os/rename (clojure.core/str dir "/a/f.txt") (clojure.core/str dir "/a/h.txt"))
        \\(clojure.core/println (os/list-dir (clojure.core/str dir "/a")) (clojure.core/not (clojure.core/= nil (os/stat (clojure.core/str dir "/a/f.txt")))))
        \\(os/rm-rf dir)
        \\(clojure.core/println (os/stat dir))
    , "hello world [1 2]\n[b f.txt g.txt] :directory 11\n[b g.txt h.txt] false\nnil\n");
    // An error of the host has the name of the error and the path.
    try expectOut(
        \\(clojure.core/println (try (os/slurp "clozy-no-such-file") (catch e [(:type e) (:error e) (:path e)])))
        \\(clojure.core/println (try (os/mkdir "clozy-no-such-dir/x") (catch e (:error e))))
        \\(clojure.core/println (try (os/cwd 1) (catch e (:error e))))
        \\(clojure.core/println (try (os/slurp 5) (catch e (:error e))))
    , "[:runtime-error :FileNotFound clozy-no-such-file]\n:FileNotFound\n:ArityMismatch\n:TypeMismatch\n");
}

/// Run a program with this standard input. Gives what it wrote to standard output and standard error.
fn runIo(src: []const u8, stdin: []const u8, out: *[]const u8, err_out: *[]const u8) !void {
    test_stdin = stdin;
    output_err = err_out;
    defer {
        test_stdin = "";
        output_err = null;
    }
    const got = try run(src, out);
    std.testing.allocator.free(got);
}

test "input and output" {
    var out: []const u8 = "";
    var err_out: []const u8 = "";
    try runIo(
        \\(clojure.core/println "first" (clojure.core/read-line))
        \\(clojure.core/println (clojure.core/read-line) (clojure.core/read-line) (clojure.core/read-line))
        \\(clojure.core/eprintln "to error" 1)
        \\(clojure.core/print "no newline" :x)
        \\(clojure.core/prn "a" [1 "b"])
    , "one\r\ntwo\nthree", &out, &err_out);
    defer std.testing.allocator.free(out);
    defer std.testing.allocator.free(err_out);
    try std.testing.expectEqualStrings("first one\ntwo three nil\nno newline :x\"a\" [1 \"b\"]\n", out);
    try std.testing.expectEqualStrings("to error 1\n", err_out);
}

test "sleep, and reading while other threads run" {
    // The thread that sleeps less gives its value first.
    try expectOut(
        \\(def c (clojure.core/chan 4))
        \\(clojure.core/spawn (fn [] (clojure.core/sleep 300) (clojure.core/put! c :slow)))
        \\(clojure.core/spawn (fn [] (clojure.core/sleep 100) (clojure.core/put! c :fast)))
        \\(clojure.core/spawn (fn [] (clojure.core/sleep 200) (clojure.core/put! c :middle)))
        \\(clojure.core/println (clojure.core/take! c) (clojure.core/take! c) (clojure.core/take! c))
    , ":fast :middle :slow\n");
    // A thread that reads does not stop the others.
    var out: []const u8 = "";
    var err_out: []const u8 = "";
    try runIo(
        \\(def line (clojure.core/spawn (fn [] (clojure.core/read-line))))
        \\(def busy (clojure.core/spawn (fn [] (loop [i 0 s 0] (if (clojure.core/< i 1000) (recur (clojure.core/+ i 1) (clojure.core/+ s i)) s)))))
        \\(clojure.core/println "worked:" (clojure.core/take! busy))
        \\(clojure.core/println "line:" (clojure.core/take! line))
    , "hello\n", &out, &err_out);
    defer std.testing.allocator.free(out);
    defer std.testing.allocator.free(err_out);
    try std.testing.expectEqualStrings("worked: 499500\nline: hello\n", out);
    // Waiting for a descriptor.
    try expectOut("(clojure.core/println (clojure.core/wait-fd 0 1) (clojure.core/sleep 0))", "true nil\n");
}

test "rest parameters, several arities and apply" {
    try expectOut("(defn f [a & more] [a more]) (clojure.core/println (f 1) (f 1 2) (f 1 2 3))", "[1 nil] [1 (2)] [1 (2 3)]\n");
    try expectOut("(clojure.core/println ((fn [& xs] (clojure.core/count xs))) ((fn [& xs] (clojure.core/count xs)) 1 2 3 4))", "0 4\n");
    try expectOut(
        \\(defn g
        \\  ([] :zero)
        \\  ([a] [:one a])
        \\  ([a b] [:two a b])
        \\  ([a b & more] [:many a b more]))
        \\(clojure.core/println (g) (g 1) (g 1 2) (g 1 2 3 4))
    , ":zero [:one 1] [:two 1 2] [:many 1 2 (3 4)]\n");
    // Several arities share the captured values and the name of the function.
    try expectInt(
        \\(defn make [k]
        \\  (fn me
        \\    ([a] (me a 1))
        \\    ([a b] (clojure.core/+ k a b))))
        \\(def f (make 10))
        \\(clojure.core/+ (f 1) (f 1 2))
    , 12 + 13);
    try expectInt("(clojure.core/+ (clojure.core/apply clojure.core/+ [1 2 3]) (clojure.core/apply clojure.core/+ 10 [20 30]) (clojure.core/apply clojure.core/+ 1 2 []) (clojure.core/apply clojure.core/+ nil))", 6 + 60 + 3 + 0);
    try expectOut("(clojure.core/println (clojure.core/apply clojure.core/str \"a\" [\"b\" \"c\"]) (clojure.core/apply clojure.core/vector 1 (clojure.core/list 2 3)) (clojure.core/apply clojure.core/+ [3 2 4]))", "abc [1 2 3] 9\n");
    // A call with the wrong number of arguments is an error.
    try expectOut(
        \\(defn h ([a] 1) ([a b c] 3))
        \\(clojure.core/println (try (h 1 2) (catch e (:error e))) (try ((fn [a b & r] 1) 1) (catch e (:error e))))
    , ":ArityMismatch :ArityMismatch\n");
    // recur in a function with a rest parameter passes the rest as a value.
    try expectInt("(defn sum [acc & more] (if more (recur (clojure.core/+ acc (clojure.core/first more)) (clojure.core/next more)) acc)) (sum 0 1 2 3 4)", 10);
}

test "quote and symbols" {
    try expectOut("(clojure.core/println 'a '(1 b [c :d \"e\"]) '{x y} (quote (quote z)) (clojure.core/symbol? 'a) (clojure.core/symbol? :a) (clojure.core/= 'a 'a) (clojure.core/= 'a (clojure.core/symbol \"a\")))", "a (1 b [c :d e]) {x y} (quote z) true false true true\n");
    try expectOut("(clojure.core/println (clojure.core/name 'foo) (clojure.core/str 'a \"-\" :b) (clojure.core/keyword 'k) (clojure.core/symbol \"s\") (clojure.core/= (clojure.core/gensym) (clojure.core/gensym)) (clojure.core/symbol? (clojure.core/gensym \"p\")))", "foo a-:b :k s false true\n");
    try expectInt("(clojure.core/count '(a b c))", 3);
    try expectInt("(def x 'a) (if (clojure.core/= x 'a) 1 2)", 1);
}

test "%maybe-global gives the value of a global, or nil" {
    try expectInt("(def x 5) (%maybe-global x)", 5);
    // The global has no value when the function reads it, and has one later.
    try expectInt("(defn early [] (%maybe-global late)) (def r (early)) (def late 7) (if (clojure.core/= r nil) (clojure.core/+ 100 (%maybe-global late)) 0)", 107);
    // A name that nothing defines is nil, not an error.
    try expectInt("(if (clojure.core/= nil (%maybe-global never-defined)) 1 2)", 1);
    // A name that the program defines in a function is found.
    try expectInt("(defn f [] 9) (%maybe-global f) (if (clojure.core/fn? (%maybe-global f)) ((%maybe-global f)) 0)", 9);
}

test "the functions of the prelude are values that %maybe-global finds" {
    try std.testing.expect(prelude_names.len > 0);
    var found = false;
    for (prelude_names) |name| {
        if (std.mem.eql(u8, name, "clojure.core/println")) found = true;
    }
    try std.testing.expect(found);
    try expectInt("(if (clojure.core/fn? (%maybe-global clojure.core/println)) 1 0)", 1);
    try expectInt("(if (clojure.core/fn? (%maybe-global clojure.core/apply)) 1 0)", 1);
}

test "a global read names a missing global, and a keyword needs no check" {
    try expectOut("(clojure.core/println (try (undefined-fn 1) (catch e (:message e))) (try (clojure.core/+ 1 never-x) (catch e (:message e))))", "UndefinedGlobal: undefined-fn UndefinedGlobal: never-x\n");
    // Defined later than the function that reads it, and read when it has a value.
    try expectInt("(defn f [] later) (def later 7) (f)", 7);
    try expectOut("(clojure.core/println :a (:a {:a 1}) 'sym (clojure.core/get {:k 2} :k))", ":a 1 sym 2\n");
}

test "a test that is a constant picks its branch" {
    try expectInt("(if :k 1 2)", 1);
    try expectInt("(if \"s\" 1 2)", 1);
    try expectInt("(if 0 1 2)", 1);
    try expectInt("(if 1.5 1 2)", 1);
    try expectInt("(if true 1 2)", 1);
    try expectInt("(if nil 1 2)", 2);
    try expectInt("(if false 1 2)", 2);
    try expectOut("(clojure.core/println (if false 1) (if false 1 (if :else 3 4)))", "nil 3\n");
}

test "each arity of a top-level function is called directly" {
    const f = "(defn f ([] 100) ([a] a) ([a b] (clojure.core/+ a b)) ([a b & r] (clojure.core/+ a (clojure.core/+ b (clojure.core/count r)))))";
    try expectInt(f ++ " (f)", 100);
    try expectInt(f ++ " (f 7)", 7);
    try expectInt(f ++ " (f 3 4)", 7);
    try expectInt(f ++ " (f 3 4 9 9 9)", 10);
    // As a value, the function still chooses its arity.
    try expectInt(f ++ " (clojure.core/apply f [3 4 9])", 8);
    // The arguments make calls of their own, which set the number of arguments too.
    try expectInt("(defn g [& xs] (clojure.core/count xs)) (g (g 1 2) (g) (g 1 2 3 4))", 3);
    try expectInt("(defn g [& xs] (clojure.core/count xs)) (clojure.core/+ (g) (g (g 1 2) 5))", 2);
    try expectInt("(defn h ([n] (h n 0)) ([n acc] (if (clojure.core/= n 0) acc (h (clojure.core/- n 1) (clojure.core/+ acc n))))) (h 10)", 55);
    // No arity fits: the call goes through the helper, which says so.
    try expectOut("(defn k ([a] a) ([a b] b)) (clojure.core/println (try (k 1 2 3) (catch e (:error e))))", ":ArityMismatch\n");
}

test "calls that do not fit in one packed number" {
    // A builtin with 40 arguments, and a closure with 300.
    try expectInt("(clojure.core/count [0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39])", 40);
    try expectInt("((fn [& xs] (clojure.core/count xs)) 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1)", 300);
}

test "empty? of each kind of value" {
    try expectOut("(clojure.core/println (clojure.core/empty? nil) (clojure.core/empty? []) (clojure.core/empty? [1]) (clojure.core/empty? {}) (clojure.core/empty? {:a 1}) (clojure.core/empty? \"\") (clojure.core/empty? \"x\"))", "true true false true false true false\n");
    try expectOut("(clojure.core/println (clojure.core/empty? (clojure.core/list)) (clojure.core/empty? (clojure.core/list 1)) (clojure.core/empty? (clojure.core/seq [1 2])) (clojure.core/empty? (clojure.core/rest [1])) (clojure.core/empty? (clojure.core/cons 1 nil)) (clojure.core/empty? (clojure.core/hash-set)))", "true false false true false true\n");
    // A loop that asks empty? of the rest of a long list each time; it did not
    // end in reasonable time when empty? counted the list.
    try expectInt("(def v (loop [v [] i 0] (if (clojure.core/< i 100000) (recur (clojure.core/conj v i) (clojure.core/+ i 1)) v))) (loop [xs (clojure.core/seq v) n 0] (if (clojure.core/empty? xs) n (recur (clojure.core/next xs) (clojure.core/+ n 1))))", 100000);
}

test "tail calls do not grow the stack" {
    // Self-tail-call (turned into local recur) and mutual tail-calls (inlined + return_call).
    try expectInt(
        \\(defn tail-sum [n acc] (if (clojure.core/= n 0) acc (tail-sum (clojure.core/- n 1) (clojure.core/+ acc n))))
        \\(tail-sum 200000 0)
    , 20000100000);
    // Small mutually recursive functions (inlined to self-loop).
    try expectInt(
        \\(defn ev [n] (if (clojure.core/= n 0) 1 (od (clojure.core/- n 1))))
        \\(defn od [n] (if (clojure.core/= n 0) 0 (ev (clojure.core/- n 1))))
        \\(ev 100000)
    , 1);
    // Non-inlineable (>14 nodes) mutually recursive fast-param functions (return_call).
    try expectInt(
        \\(defn ping [n a b]
        \\  (let [x (clojure.core/+ a 1) y (clojure.core/+ b 2)]
        \\    (if (clojure.core/= n 0) (clojure.core/+ x y) (pong (clojure.core/- n 1) y x))))
        \\(defn pong [n a b]
        \\  (let [x (clojure.core/+ a 1) y (clojure.core/+ b 2)]
        \\    (if (clojure.core/= n 0) (clojure.core/+ x y) (ping (clojure.core/- n 1) y x))))
        \\(ping 100000 0 0)
    , 300003);
    // Table-slot (>8 args) mutually recursive functions (return_call reusing frame).
    try expectInt(
        \\(defn wide-a [n a b c d e f g h]
        \\  (if (clojure.core/= n 0) (clojure.core/+ a b c d e f g h) (wide-b (clojure.core/- n 1) b c d e f g h (clojure.core/+ a 1))))
        \\(defn wide-b [n a b c d e f g h]
        \\  (if (clojure.core/= n 0) (clojure.core/+ a b c d e f g h) (wide-a (clojure.core/- n 1) b c d e f g h (clojure.core/+ a 1))))
        \\(wide-a 50000 0 0 0 0 0 0 0 0)
    , 50000);
    // Tail call inside try must NOT bypass catch/finally.
    try expectOut(
        \\(defn boom [x] (clojure.core/throw x))
        \\(defn wrap [x] (try (boom x) (catch e [:caught e])))
        \\(clojure.core/println (wrap :ok))
    , "[:caught :ok]\n");
}

test "hygienic inlining, predicates, fast builtins and overflow boundaries" {
    // Caller shadows a global used inside an inlined helper, and shares param names.
    try expectOut(
        \\(defn helper [x y] (if (clojure.core/map? x) (clojure.core/+ y 1) (clojure.core/- y 1)))
        \\(let [map? (fn [v] false) x 10 y 20]
        \\  (clojure.core/println (helper {:a 1} x) (helper 0 y) (clojure.core/apply helper [{:a 1} 5])))
    , "11 19 6\n");
    // Constant-operand arithmetic boundaries and float fallback.
    try expectOut(
        \\(defn e [f] (try (f) (catch ex (:error ex))))
        \\(clojure.core/println (e (fn [] (clojure.core/+ 4611686018427387903 1)))
        \\         (e (fn [] (clojure.core/- -4611686018427387904 1)))
        \\         (clojure.core/+ 0 -4611686018427387904)
        \\         (clojure.core/- 0 -4611686018427387903)
        \\         (e (fn [] (clojure.core/- 0 -4611686018427387904)))
        \\         (clojure.core/+ 1.5 1) (clojure.core/- 1.5 1) (clojure.core/* 2.5 0) (clojure.core/* 2.5 1))
    , ":Overflow :Overflow -4611686018427387904 4611686018427387903 :Overflow 2.5 0.5 0.0 2.5\n");
    // Loop fixnum inference must back off when a branch recurs with a float or shadowed local.
    try expectOut(
        \\(clojure.core/println
        \\  (loop [i 0] (if (clojure.core/= i 0) (recur 1.5) (clojure.core/+ i 1)))
        \\  (loop [i 0] (if (clojure.core/= i 0) (let [i 2.5] (recur i)) (clojure.core/+ i 1))))
    , "2.5 3.5\n");
    // Inline predicates and fast 1-arg builtins on both fast and fallback types.
    try expectOut(
        \\(let [a (clojure.core/atom 7)]
        \\  (clojure.core/println (clojure.core/int? 1) (clojure.core/int? 1.5) (clojure.core/int? nil)
        \\           (clojure.core/number? 1) (clojure.core/number? 1.5) (clojure.core/number? "x")
        \\           (clojure.core/seq? (clojure.core/list 1)) (clojure.core/seq? '()) (clojure.core/seq? (clojure.core/list)) (clojure.core/seq? (clojure.core/seq [1])) (clojure.core/seq? [1]) (clojure.core/seq? nil)
        \\           (clojure.core/identical? :k :k) (clojure.core/identical? 1 1) (clojure.core/identical? 1 2)
        \\           (clojure.core/bit-not 0) (clojure.core/bit-not 5) (clojure.core/bit-not -1)
        \\           (clojure.core/first nil) (clojure.core/first (clojure.core/list 9 8)) (clojure.core/first [4 5])
        \\           (clojure.core/next nil) (clojure.core/next (clojure.core/list 9 8)) (clojure.core/next [4 5])
        \\           (clojure.core/count nil) (clojure.core/count [1 2 3]) (clojure.core/count {:a 1 :b 2}) (clojure.core/count "abc")
        \\           (clojure.core/deref a)))
    , "true false false true true false true true true true false false true true false -1 -6 0 nil 9 4 nil (8) (5) 0 3 2 3 7\n");
    // Lazy spilling under aggressive GC with branches, direct calls, and closures.
    try expectInt(
        \\(clojure.core/set-gc-threshold 1)
        \\(defn mk [x] [x x {:k x}])
        \\(defn use-both [a b flag]
        \\  (let [v1 (mk a) v2 (mk b)]
        \\    (if flag
        \\      (clojure.core/+ (clojure.core/nth v1 0) (:k (clojure.core/nth v2 2)) (clojure.core/count (mk (clojure.core/+ a b))))
        \\      (clojure.core/+ (:k (clojure.core/nth v1 2)) (clojure.core/nth v2 0) (clojure.core/count (mk (clojure.core/* a b)))))))
        \\(loop [i 0 s 0]
        \\  (if (clojure.core/< i 80)
        \\    (recur (clojure.core/+ i 1) (clojure.core/+ s (use-both i (clojure.core/+ i 1) (clojure.core/= (clojure.core/rem i 2) 0))))
        \\    s))
    , 80 * 3 + 79 * 80 + 80);
}

test "the arguments of an inlined call stay alive when a later one collects" {
    try expectOut(
        \\(clojure.core/set-gc-threshold 1)
        \\(defn pair [a b] [a b])
        \\(defn mk [x]
        \\  (loop [i 0 acc []]
        \\    (if (clojure.core/< i 50)
        \\      (recur (clojure.core/+ i 1) (clojure.core/conj acc [x i (clojure.core/str "s" i)]))
        \\      (clojure.core/count acc))))
        \\(loop [i 0]
        \\  (if (clojure.core/< i 5)
        \\    (do
        \\      (clojure.core/println (pair (clojure.core/vector "keep" i (clojure.core/str "me" i)) (mk i)))
        \\      (recur (clojure.core/+ i 1)))
        \\    nil))
    ,
        \\[[keep 0 me0] 50]
        \\[[keep 1 me1] 50]
        \\[[keep 2 me2] 50]
        \\[[keep 3 me3] 50]
        \\[[keep 4 me4] 50]
        \\
    );
    // The parameter names do not hide the locals of the caller while the later arguments run.
    try expectOut(
        \\(clojure.core/set-gc-threshold 1)
        \\(defn pair [a b] [a b])
        \\(defn churn [v]
        \\  (loop [i 0 acc []]
        \\    (if (clojure.core/< i 30) (recur (clojure.core/+ i 1) (clojure.core/conj acc [v i])) [v (clojure.core/count acc)])))
        \\(let [a "outer"]
        \\  (clojure.core/println (pair (clojure.core/vector "arg0" a) (churn a))))
    , "[[arg0 outer] [outer 30]]\n");
}

test "the protocol bits match %flagged of core.clj" {
    // Bit i of the protocols of a type is the protocol at place i in %flagged.
    const L = @import("rt/layout.zig");
    const names = [_][]const u8{ "Seqable", "Counted", "ILookup", "Associative", "IPersistentMap", "IPersistentCollection", "IPersistentSet", "Indexed", "IDeref", "Comparable", "IEquiv", "IHash", "IPrint", "IFn" };
    const bits = [_]usize{ L.Protocol.seqable, L.Protocol.counted, L.Protocol.lookup, L.Protocol.associative, L.Protocol.map, L.Protocol.collection, L.Protocol.set, L.Protocol.indexed, L.Protocol.deref, L.Protocol.comparable, L.Protocol.equiv, L.Protocol.hash, L.Protocol.print, L.Protocol.invoke };
    const src = @embedFile("core.clj");
    const start = std.mem.indexOf(u8, src, "(def %flagged").?;
    const open = std.mem.indexOfScalarPos(u8, src, start, '[').?;
    const close = std.mem.indexOfScalarPos(u8, src, open, ']').?;
    var it = std.mem.tokenizeAny(u8, src[open + 1 .. close], " \n\t");
    var i: usize = 0;
    while (it.next()) |name| : (i += 1) {
        try std.testing.expect(i < names.len);
        try std.testing.expectEqualStrings(names[i], name);
        try std.testing.expectEqual(@as(usize, 1) << @intCast(i), bits[i]);
    }
    try std.testing.expectEqual(names.len, i);
}

test "the bitmap has a bit for each heap word and a size of whole words" {
    const sizes = [_]usize{ 1, 63, 64, 65, 16777232, 16777272, 20000000, 20000008, 20000064, 20000100, 33554432 };
    for (sizes) |max| {
        const bytes = heap.bitmapBytes(max);
        try std.testing.expectEqual(@as(usize, 0), bytes % 8);
        // The bit of the last word of the heap is inside the bitmap.
        const last_bit = (max - 1) / 8;
        try std.testing.expect(last_bit / 8 < bytes);
    }
}

/// True if the code of the program has a poll for the collector.
fn hasPoll(src: []const u8) !bool {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const forms = try reader.readAll(arena_state.allocator(), src);
    try vmhost.init(.{ .args = &.{} });
    const m = try vmrun.Machine.create(gpa);
    defer m.destroy();
    _ = m.compile(.{ .forms = forms }) orelse return error.CompileFailed;
    for (m.gen.protos.items) |p| {
        for (p.code[0..p.len]) |ins| if (ins.h == vm.op_poll) return true;
    }
    return false;
}

test "a loop polls when a call may allocate" {
    // A value that is called can be a builtin that allocates.
    try std.testing.expect(try hasPoll("(let [f clojure.core/list] (loop [x 0] (f x) (recur x)))"));
    // A local that has the name of a pure builtin.
    try std.testing.expect(try hasPoll("(let [not clojure.core/list] (loop [x 0] (not x) (recur x)))"));
    try std.testing.expect(try hasPoll("(loop [x 0] (let [not clojure.core/list] (not x)) (recur x))"));
    // A global that holds a builtin.
    try std.testing.expect(try hasPoll("(def f clojure.core/list) (loop [x 0] (f x) (recur x))"));
    // A function with a rest parameter: the call allocates the rest list.
    try std.testing.expect(try hasPoll("(defn ignore [& xs] nil) (loop [x 0] (ignore 1 2 3) (recur x))"));
    // A prelude op that allocates.
    try std.testing.expect(try hasPoll("(loop [x 0] (clojure.core/read-line) (recur x))"));
    // Pure builtins and a function of fixed arity need no poll.
    try std.testing.expect(!try hasPoll("(loop [x 0] (clojure.core/not x) (recur x))"));
    try std.testing.expect(!try hasPoll("(defn id [y] y) (loop [x 0] (id x) (recur x))"));
}
