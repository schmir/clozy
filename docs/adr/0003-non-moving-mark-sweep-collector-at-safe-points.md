# A non-moving mark-and-sweep collector at safe points

Status: accepted

`src/rt/heap.zig` implements a non-moving mark-and-sweep garbage collector.
It marks from the register stacks of all green threads, registered
linear-memory root ranges (interner tables), registered runtime variables,
and the root hook (the constants and globals of every VM machine and the
fields of waiting threads), then sweeps and coalesces adjacent free blocks.

Allocation never triggers a collection directly. When allocated bytes pass
the collection threshold (the larger of 8 MB and the current live size,
clamped so the 8 MB floor is at most a quarter of the heap limit),
allocation sets `Cell.gc_pending`. The VM polls `gc_pending` (`op_poll`) at
function entry and before `recur` jumps in functions that allocate, where
every live value is in a frame register.

We chose this design so runtime builtins can hold heap values in plain Zig
local variables while allocating—with no handle tables or write barriers—and
so the host can safely hold pointers into linear memory (for example,
zero-copy string references, ADR 0012), which forbids moving objects.

An object-start bitmap keeps one bit per 8 bytes of heap. A root word is
followed only if its start bit is set, so stale slots in VM frames are safe:
at worst they keep an object alive until overwritten.

## Consequences

- **Rule:** a builtin does not call back into program code, and it never
  triggers collection. The one exception is the conversion of an instance of
  a map type or a set type for `=`, `hash` and printing (ADR 0023). The
  collector can run in that call. It then also reads the native stack word
  by word, up to the top of the outermost run of the VM. A word that is the
  address of an object, or points into one, keeps it alive. This is safe
  because the collector never moves objects (`heap.native_scan`). Operations
  that invoke program functions (`reduce`, `sort-by` key extraction, custom
  comparators, protocol dispatch) are written in `src/core.clj` or evaluate
  user callbacks in program code first.
- A builtin loop cannot free intermediate garbage until it returns. Builders
  that know or grow into the final size (`vec.fromSlice`, `vec.Buf`,
  `clojure.string/join`) avoid waste; native construction of large maps and
  sets still allocates per entry.
- Performance optimizations: the largest free run after a sweep becomes a
  bump-allocation region, small free blocks up to 64 words use size-classed
  free lists with a 64-bit occupancy mask, and start bits for bump-allocated
  objects are marked in one batch at the next collection.
- The heap limit comes from the host (`host_heap_limit`): 1 GB by default,
  configurable via `CLOZY_HEAP_MAX` between 16 MB and 3 GB. The start bitmap
  is reserved for the limit but only faulted in as the heap grows. Exceeding
  the limit raises a fatal `OutOfMemory` that `catch` cannot intercept.
- A program that allocates less than the threshold never collects; one that
  allocates more can retain up to 8 MB of garbage before collecting.
