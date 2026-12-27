//! What the code of the compiler and the runtime must agree on: the form of
//! the values and of the objects. This file has no code that runs on its own.
//!
//! A value is 64 bits wide:
//!   bit 0 is 1:        an integer of 63 bits, in the bits above bit 0
//!   low 3 bits are 0:  the address of an object (never 0)
//!   low 2 bits are 10: nil, false or true
//!
//! An object starts with a header word. The kind is in the low 8 bits, the mark
//! of the collector is bit 8, and the number of words after the header is in the
//! upper 32 bits. Every object has at least one word after its header.
//!
//! A word after the header is a value, or a number that is written as an
//! integer value (shifted, with bit 0 set). The collector reads every word of
//! some kinds as a value, and ignores a word that is not the address of an
//! object. So a number that is not shifted is safe, but it may keep an object
//! alive that is not needed.

pub const nil: u64 = 2;
pub const false_: u64 = 6;
pub const true_: u64 = 10;

pub const fix_max: i64 = (1 << 62) - 1;
pub const fix_min: i64 = -(1 << 62);

pub const Kind = struct {
    /// A block that is not in use.
    pub const free = 0;
    /// word 0: the code (low 32 bits), the arity (next 31 bits), `native_flag`.
    /// The next words: the values that the function captured.
    pub const function = 1;
    /// word 0: the length in bytes. Then the bytes.
    pub const string = 2;
    /// word 0: the hash, word 1: the length in bytes. Then the bytes.
    pub const keyword = 3;
    /// words: count, shift, root, tail
    pub const vector = 4;
    /// The children of a node of a vector, or the values of a leaf.
    pub const vnode = 5;
    /// words: count, root
    pub const map = 6;
    /// word 0: the bitmap. Then two words for each bit: a key and a value, or
    /// 0 and a node.
    pub const mnode = 7;
    /// Keys and values, one after the other. All have the same hash.
    pub const cnode = 8;
    /// words: first, rest
    pub const cons = 9;
    /// words: vector, index
    pub const vseq = 10;
    /// Memory that is never freed and never scanned.
    pub const permanent = 11;
    /// words: value
    pub const atom = 12;
    /// words: capacity, closed, buffer, head, count, takers, putters. The
    /// takers and the putters are lists of the numbers of the threads that wait.
    pub const chan = 13;
    /// Like a keyword: word 0 is the hash, word 1 the length in bytes, then the bytes.
    pub const symbol = 14;
    /// The empty list `()`. There is one, and it is not nil. It has one word, which is not used.
    pub const empty_list = 15;
    /// words: the map from each member to true
    pub const set = 16;
    /// word 0: the 64 bits of an f64. The collector does not scan it.
    pub const float = 17;
    /// words: dispatch closure (any_arity program function), state atom
    pub const multifn = 18;
    /// words: name (string), fields (vector of keywords or nil), mut_mask (fixnum),
    /// inline_impls (map or nil), to_string (function or nil), protocols (a
    /// number: bit i is set when the type implements the ith protocol of
    /// %flagged in core.clj)
    pub const type_desc = 19;
    /// word 0: type_desc; words 1..n: field values
    pub const instance = 20;
    /// words: the source string, the number of groups (a number)
    pub const regex = 21;
};

/// The bits in word 5 of a type descriptor (ADR 0023). The first nine are the
/// protocols that builtins hand over to an instance of the type. The number of
/// a protocol is its place in %flagged of core.clj. `tree` is not a protocol:
/// it says that the type is a sorted map or set of core.clj, with the comparator
/// in field 1 and a tree in field 2 (a node is the vector [key value left right
/// size], and the empty tree is nil). The printer, `=` and `hash` of the runtime
/// read the tree. A type with `tree` also has `map` or `set`.
pub const Protocol = struct {
    pub const seqable = 1 << 0;
    pub const counted = 1 << 1;
    pub const lookup = 1 << 2;
    pub const associative = 1 << 3;
    pub const map = 1 << 4;
    pub const collection = 1 << 5;
    pub const set = 1 << 6;
    pub const indexed = 1 << 7;
    pub const deref = 1 << 8;
    pub const comparable = 1 << 9;
    pub const equiv = 1 << 10;
    pub const hash = 1 << 11;
    pub const print = 1 << 12;
    pub const invoke = 1 << 13;
    pub const tree = 1 << 20;
};

/// The collector reads all the words of these kinds as values.
pub fn scans(kind: u8) bool {
    return switch (kind) {
        Kind.function, Kind.vector, Kind.vnode, Kind.map, Kind.mnode, Kind.cnode, Kind.cons, Kind.vseq, Kind.atom, Kind.chan, Kind.set, Kind.multifn, Kind.type_desc, Kind.instance, Kind.regex => true,
        else => false,
    };
}

pub fn header(kind: u8, words: u64) u64 {
    return @as(u64, kind) | (words << 32);
}

/// Marks a function that takes any number of arguments.
pub const any_arity: u32 = 0x7fff_ffff;

/// A call of a builtin with its number, the slot of its frame and the number of
/// arguments in one i32: id | argc << native_id_bits | slot << (native_id_bits +
/// native_argc_bits). A call that does not fit uses three numbers.
pub const native_id_bits = 9;
pub const native_argc_bits = 5;
/// A call through the helper with the slot of its frame and the number of
/// arguments in one i32: argc | slot << call_argc_bits.
pub const call_argc_bits = 8;

/// In the packed strings of a program (runtime.zig, rt_unpack_strings): the
/// length that says a float follows.
pub const packed_float: u32 = 0xffff_ffff;

/// The top bit of the first word of a function: the code is a function of the
/// runtime (a builtin). Other code is a function of the VM (vm.zig, FnInfo).
pub const native_flag: u64 = 1 << 63;

/// Words that the runtime and the VM share (heap.cells), as byte offsets.
pub const Cell = struct {
    /// The start of the stack of the thread that runs.
    pub const sp = 0;
    /// A function must not have a frame that ends after this address.
    pub const limit = 4;
    /// The number of arguments of the last call of a function with any_arity.
    pub const argc = 8;
    /// 1 when the heap has grown enough that a collection is due.
    pub const gc_pending = 12;
};
