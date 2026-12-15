build --target takes the stubs of another platform from a release, where
each platform has a directory with clozy and clozy-rt. A link to clozy
finds the release too.

  $ . "$TESTDIR/../setup.sh"
  $ bindir=$(dirname "$CLOZY")
  $ mkdir -p release/here release/there release/lean bin
  $ cp "$CLOZY" "$bindir/clozy-rt" release/here/
  $ cp "$CLOZY" "$bindir/clozy-rt" release/there/
  $ cp "$bindir/clozy-rt" release/lean/
  $ ln -s ../release/here/clozy bin/clozy
  $ echo '(println "args" (count (command-line-args)))' > hi.clj

  $ bin/clozy build hi.clj -o hi --target there
  $ ./hi a b
  args 2
  $ bin/clozy build hi.clj -o hi-full --target there --with-compiler
  $ ./hi-full
  args 0

The program is the stub with the payload after it.

  $ cmp -n "$(wc -c < release/there/clozy-rt)" hi release/there/clozy-rt
  $ cmp -n "$(wc -c < release/there/clozy)" hi-full release/there/clozy

--runtime takes a stub with the compiler too.

  $ bin/clozy build hi.clj -o hi-rt --runtime release/there/clozy --with-compiler
  $ ./hi-rt
  args 0

A missing stub names the platforms that the release has.

  $ bin/clozy build hi.clj -o x --target nowhere 2>&1 | sed "s|$(pwd -P)|ROOT|"
  no clozy-rt for platform nowhere in ROOT/release. The platforms are: here, lean, there
  $ bin/clozy build hi.clj -o x --target lean --with-compiler 2>&1 | sed "s|$(pwd -P)|ROOT|"
  no clozy for platform lean in ROOT/release. The platforms are: here, there
  $ bin/clozy build hi.clj -o x --target ../release/there 2>&1 | sed "s|$(pwd -P)|ROOT|"
  no clozy-rt for platform ../release/there in ROOT/release. The platforms are: here, lean, there

--target and --runtime do not go together.

  $ bin/clozy build hi.clj -o x --target there --runtime release/there/clozy-rt 2>&1 | head -1
  usage:
