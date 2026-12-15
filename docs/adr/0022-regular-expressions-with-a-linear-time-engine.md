# Regular expressions use a linear-time engine from a library

Status: accepted

`#"re"` has always read as `(re-pattern "re")`. The run-time side is
`src/rt/regex.zig`, on top of zoptia0regex, a Zig port of Go's `regexp`
(RE2), version 0.8.1 (Apache-2.0). It is a dependency in `build.zig.zon`,
pinned to the commit of the tag `v0.8.1` by its hash. `build.zig` gives it
to the runtime, the compiler, and the generator of the core snapshot as the
module `regex`. The library has no patches. To change it, copy it into the
repository again.

## Why a library, and why this one

A script needs `re-find`, `re-seq`, and `split` and `replace` with a
pattern. A backtracking engine of our own would be about 1,000 lines to
write and to test. Three libraries were tried in the same program,
`clozy-rt` for x86_64 Linux, at 257 KB without a regular expression:

| Engine                    | Stub   | Notes                                      |
| ------------------------- | ------ | ------------------------------------------ |
| PCRE2 10.49, ASCII only   | 353 KB | `\w` and `.` work on bytes, not characters |
| PCRE2 10.49, with Unicode | 555 KB | lookaround and backreferences              |
| zoptia0regex              | 451 KB | RE2 syntax, Unicode, no C code             |

The strings are UTF-8, so the ASCII-only build of PCRE2 was not an option.
zoptia0regex costs 104 KB less than PCRE2 with Unicode, builds on the 6
targets that were tried (Linux, macOS, FreeBSD and OpenBSD, on arm64 and
x86_64) with no C code, and takes time in proportion to the text. A pattern
like `(a+)+$` is no danger to a script that reads patterns from its input.

## The pattern value

A pattern is an object of the kind `regex`: word 0 is the source string,
word 1 the number of groups. The collector scans both words. The compiled
program is not in the object. A cache of 32 programs, by source and by
whether the program must match all of the text, lives in the C heap. When
the cache is full, the oldest entry is freed. So the collector needs no
finalizer, a pattern that nobody uses costs nothing, and a literal in a loop
does not compile again and again. The program of `re-matches` is the source
in `\A(?:...)\z`, because the engine has no search for a full match.

The memory of the programs and of the search state is in the C heap. The
limit of the heap of the VM does not count it.

## Consequences

- The syntax is RE2, not Java. There is no lookaround, backreference,
  possessive quantifier or atomic group, and `\w`, `\d`, `\s` and `\b` know
  only ASCII. The user-visible list is in `REFERENCE.md`. A script that
  needs the other features needs another engine behind `src/rt/regex.zig`:
  no other file knows the library.
- A pattern that is not valid raises `:InvalidRegex` when `re-pattern` runs.
  The message is the one of Go's `regexp/syntax`.
- `re-find`, `re-matches` and `re-seq` give a string, or a vector of the
  match and the groups, as Clojure does. A pattern is compared by identity.
- A builtin cannot call a function (ADR 0011). `string/replace` and
  `string/replace-first` with a function are in `core.clj`, on top of
  `%re-parts`, which gives the text between the matches and the matches.
  Both names are in the list of names that `core.clj` may redefine
  (`src/expand.zig`), and the builtins stay as `%string/replace` and
  `%string/replace-first`.
- `clozy-rt` grew from 257 KB to 451 KB.
- The Unicode tables of the library (`unicode_tables.zig`, `fold_table.zig`)
  are part of that growth. If the size matters, measure them first.
