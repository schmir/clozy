# Values are tagged 64-bit words

Status: accepted

Every value is a `u64` (`src/rt/layout.zig`):

- bit 0 is 1: a signed 63-bit integer in the upper 63 bits;
- the low 3 bits are 0: the offset of an object in linear memory (never 0);
- the low 2 bits are `10`: `nil` (2), `false` (6), or `true` (10).

Every heap object starts with an 8-byte header word: the kind in the low 8
bits, the GC mark bit at bit 8, and the number of payload words in the upper
32 bits.

This representation lets VM fast handlers (`src/vm.zig`) perform integer
arithmetic, comparisons, and truth tests in line with a short tag check
(`l & r & 1`) and tail-call a slow path into `src/rt/builtins.zig`
(`builtins.add`, `builtins.lt`, etc.) only for floats, overflow, or errors.
Truthiness checks test `v == nil or v == false_`. Equality of `nil`,
booleans, integers, keywords, and symbols reduces to word equality because
keywords and symbols are interned.

## Consequences

- There are no big integers or ratios. Integer arithmetic that overflows 63
  bits throws `Overflow`. `1N` reads as an integer, `1.5M` as a float, exact
  ratios such as `4/2` as an integer, and other ratios such as `1/2` as a
  float (`src/rt/number.zig`).
- Floats are boxed heap objects (`Kind.float`).
- The collector treats a word as a heap pointer only when the object-start
  bitmap says an object starts at that offset (ADR 0003). An unshifted
  number in an object or stale frame slot is therefore memory-safe, though
  at worst it can retain an object.
