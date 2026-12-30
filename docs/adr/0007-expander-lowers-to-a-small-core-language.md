# The expander lowers everything to a small core language

Status: accepted

`src/expand.zig` transforms read forms into a small core language that
`src/vmgen.zig` compiles for the VM (ADR 0001): literals, names, `if`, `do`,
`let` and `loop` with plain bindings, `recur`, `fn` with plain parameters,
`def`, `defn`, `%defonce`, `try`, `quote`, and calls. The expander handles
namespaces, destructuring, syntax-quote, macros, `:pre`/`:post`,
`defprotocol`, `deftype`, `reify`, `new`, and `set!`.

Namespaces are resolved completely at compile time by renaming. A definition
in namespace `a.b` becomes the global `a.b/name`. The core library and
`user` use plain names, so `clojure.core/inc` is `inc`. `clojure.string`
maps to the built-in `string` namespace of the runtime. There are no vars
and no `*ns*` at run time; `#'x` compiles to code that throws `Unsupported`.

Lowering everything in the expander keeps the code generator simple: it
never needs to know about namespaces, destructuring patterns, or macros.

## Consequences

- `require` locates `my.lib` in `my/lib.clj` (then `.cljc`) in the program's
  directory, the root implied by its `ns`, and each `-I` directory. Embedded
  standard-library namespaces win over files on disk (ADR 0019).
- A name must be defined, or declared with `declare`, before another form
  uses it, as in Clojure. The expander does not scan a namespace for its
  names first. When a namespace defines a name that an earlier form of the
  namespace used as a plain global, the expander gives the error
  `UsedBeforeDefinition`. The check does not find a use of a name that the
  program had already defined in the plain namespace, and it does not apply
  to the plain namespace.
- `::kw` and `::alias/kw` are resolved by the expander because the reader
  does not track namespaces.
- Reader conditionals (`#?`, `#?@`) select `:clozy` or `:default`.
- Compile errors report the file, line, and column of the innermost source
  form using source positions captured by the reader.
