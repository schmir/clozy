# Cooperative green threads on one OS thread

Status: accepted

All green threads run cooperatively on a single OS thread
(`src/rt/sched.zig`, `src/vm.zig`). Up to 1,024 threads can exist at once.
Each thread has its own VM register stack in linear memory: 1 MB for the
main thread and 64 KB for spawned threads.

The runtime itself never suspends. Every operation that may wait (`take!`,
`put!`, `yield`, `sleep`, `wait-fd`, `read-line`, and non-blocking output
such as `print` and `println`) is executed by a VM wait instruction that
calls a `*_try` function in `src/rt/sched.zig`. If the operation cannot
finish immediately, `*_try` marks the thread as waiting and returns `0`. The
VM saves the thread's instruction pointer and frame pointer and returns from
the dispatch chain to the scheduler loop (`vm.run`). Because builtins never
call back into the VM, the native stack is empty at every thread switch.

When a channel partner completes a waiting `take!` or `put!`, it performs
the transfer on behalf of the waiting thread and stores the result in that
thread's `completed`/`received` fields. When the scheduler later resumes the
thread at the same instruction, the next `*_try` call returns the stored
result. When no thread is runnable, the scheduler sleeps in host `poll`
until a descriptor is ready or the earliest timer deadline expires.

## Consequences

- There is no preemption. A thread that runs a tight loop without waiting or
  yielding keeps the CPU.
- Thread switches are fast because no native stack or register state needs
  to be saved—only the VM's instruction pointer and frame pointer.
- Standard output and error are written in non-blocking 512-byte chunks, so
  a full pipe blocks only the writing green thread while other threads keep
  running.
- A deadlock (no runnable thread and no pending timers or file descriptors)
  is a fatal error that cannot be caught.
- OS signals arrive through a pipe watched with `wait-fd`, and
  `clozy.signal` (`src/signal.clj`) spawns each signal handler as a new
  green thread.
