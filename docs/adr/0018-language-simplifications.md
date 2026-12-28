# Deliberate differences from Clojure

Status: accepted

Clozy follows Clojure syntax and core library names, but omits features that
depend on the JVM or would significantly enlarge the runtime:

- **No character type.** `\a` reads as a one-character string. The compiler
  and runtime readers share `src/rt/char.zig`.
- **Strings are UTF-8 bytes, and characters are code points.** `count`,
  `subs`, `nth`, and `index-of` count Unicode code points, making them
  linear in string length. An invalid UTF-8 byte is treated as a character
  of its own. Case mapping covers Latin, Greek, Cyrillic, and Armenian using
  compact rules rather than full Unicode tables (`src/rt/utf8.zig`).
- **Lazy sequences only for infinite sources** (ADR 0025) and **no big
  numbers or ratios** (ADR 0002).
- **No vars, no `*ns*`, and no runtime metadata.** Metadata is parsed and
  discarded (except mutable field hints on `deftype`, ADR 0017).
- **The empty list `()` is a singleton object.** It is not `nil`, it is
  truthy, and it equals an empty vector.
- **No tagged literals.** `#inst` and `#uuid` compile to code that throws
  `Unsupported`, so files containing them in unexecuted branches still
  compile.

These simplifications keep the runtime and every packed executable small.
`REFERENCE.md` documents the language in full.
