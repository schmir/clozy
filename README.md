# clozy

clozy is a small Clojure-like language implemented in Zig with the following
goals in mind:

- allow easy cross-platform development
- ship small executables as standalone binaries

clozy runs on macOS, Linux and the BSDs. Windows is not supported.

The code was mostly written by AI.

## Installation

Download the archive from the GitHub releases page, unpack it and run the
`install.sh` inside the archive. This installs clozy binaries for all
supported platforms in `~/.local/share/clozy/` and puts a symlink for the
current system into `~/.local/bin`.

`clozy` will start a REPL.

## Using clozy

Create a file `hello.clj` with the following content and make it executable
with `chmod +x ./hello.clj`:

```clojure
#!/usr/bin/env clozy
(ns user
  (:require [babashka.cli :as cli]))

(defn main [args]
  (let [{:keys [username]} (cli/parse-opts args
                                           {:spec {:username {:alias :u
                                                              :default "world"}}})]
    (println "Hello" username)))

(main *command-line-args*)
```

`clozy hello.clj` or `./hello.clj` will run the code in `hello.clj`.

Build a standalone executable `hello` for the current platform with:

```sh
clozy build hello.clj -o hello
```

Build a standalone executable for another platform with:

```sh
clozy build hello.clj --target freebsd-arm64 -o hello
```

`--target` takes one of these platforms: `linux-x86_64`, `linux-aarch64`,
`macos-arm64`, `macos-x86_64`, `freebsd-arm64`, `freebsd-amd64`,
`openbsd-arm64` and `openbsd-amd64`.

## License

clozy is licensed under the Eclipse Public License 1.0. See `LICENSE`. Some
parts derive from other projects: Clojure, babashka/cli and babashka/fs. The
regular expressions run on zoptia0regex, a Zig port of the Go `regexp`
package (Apache-2.0). `THIRD-PARTY-NOTICES.md` gives the licenses and
notices of all of them.
