clozy reports its version on the command line and through (clozy-version).

  $ . "$TESTDIR/../setup.sh"

--version, -V and version all print the same line: "clozy <semver>".

  $ out=$(clozy --version)
  $ printf '%s\n' "$out"
  clozy [0-9]+\.[0-9]+\.[0-9]+([+-].+)? (re)
  $ test "$(clozy -V)" = "$out"
  $ test "$(clozy version)" = "$out"

(clozy-version) returns the version string without the "clozy " prefix, in
clozy run, in a packed program, and with --with-compiler.

  $ ver=${out#clozy }
  $ cat > show.clj <<'EOF'
  > (println (clozy-version))
  > (println (command-line-args))
  > EOF
  $ test "$(clozy run show.clj | head -n 1)" = "$ver"
  $ clozy build show.clj -o show
  $ test "$(./show | head -n 1)" = "$ver"
  $ clozy build show.clj -o show-full --with-compiler
  $ test "$(./show-full | head -n 1)" = "$ver"

A packed program built with --with-compiler passes --version to the program
instead of handling it as a clozy flag.

  $ ./show-full --version | tail -n 1
  [--version]

(clozy-version) takes no arguments.

  $ echo '(println (try (clozy-version 1) (catch e (:error e))))' > bad.clj
  $ clozy run bad.clj
  :ArityMismatch
