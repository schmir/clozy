install.sh installs a release to PREFIX/share/clozy and links clozy of this
system into PREFIX/bin. The test makes a release with the clozy under test
for every platform, so the script finds its platform on each system.

  $ . "$TESTDIR/../setup.sh"
  $ bindir=$(dirname "$CLOZY")
  $ platforms="linux-x86_64 linux-aarch64 macos-arm64 macos-x86_64 openbsd-arm64 openbsd-amd64 freebsd-arm64 freebsd-amd64"
  $ for p in $platforms; do
  >     mkdir -p "release/share/clozy/$p"
  >     cp "$CLOZY" "$bindir/clozy-rt" "release/share/clozy/$p/"
  > done
  $ cp "$TESTDIR/../../install.sh" release/
  $ root=$(pwd -P)

A directory without clozy-rt is not a platform, and the script does not copy it.

  $ mkdir release/share/clozy/notes

  $ release/install.sh "$root/prefix" | sed "s|$root|ROOT|g"
  installed ROOT/prefix/bin/clozy (*), with the stubs of: freebsd-amd64 freebsd-arm64 linux-aarch64 linux-x86_64 macos-arm64 macos-x86_64 openbsd-amd64 openbsd-arm64 (glob)
  ROOT/prefix/bin is not in PATH. Add it, for example in your shell profile: export PATH="ROOT/prefix/bin:$PATH"
  $ readlink prefix/bin/clozy
  \.\./share/clozy/(linux|macos|openbsd|freebsd)-[a-z0-9_]+/clozy (re)
  $ ls prefix/share/clozy
  freebsd-amd64
  freebsd-arm64
  linux-aarch64
  linux-x86_64
  macos-arm64
  macos-x86_64
  openbsd-amd64
  openbsd-arm64

The link builds programs for this system and, with --target, for the others.

  $ echo '(println "ok" (count (command-line-args)))' > hi.clj
  $ prefix/bin/clozy build hi.clj -o hi
  $ ./hi a
  ok 1
  $ prefix/bin/clozy build hi.clj -o hi-arm --target linux-aarch64
  $ cmp -n "$(wc -c < prefix/share/clozy/linux-aarch64/clozy-rt)" hi-arm prefix/share/clozy/linux-aarch64/clozy-rt

With PREFIX/bin in PATH, the script gives no hint.

  $ PATH="$root/prefix/bin:$PATH" release/install.sh "$root/prefix" | sed "s|$root|ROOT|g"
  installed ROOT/prefix/bin/clozy (*), with the stubs of: * (glob)

A new installation replaces the earlier one.

  $ touch prefix/share/clozy/old
  $ release/install.sh "$root/prefix" > /dev/null
  $ test -e prefix/share/clozy/old || echo gone
  gone

A release without the binaries of this system fails and keeps the installation.

  $ mkdir -p empty/share/clozy
  $ cp release/install.sh empty/
  $ empty/install.sh "$root/prefix" 2>&1 | sed "s|$root|ROOT|g"
  install.sh: ROOT/empty/share/clozy has no *-*/clozy. Run the script in the unpacked archive. (glob)
  $ ls prefix/share/clozy | wc -l | tr -d ' '
  8

Too many arguments.

  $ release/install.sh a b
  usage: ./install.sh [PREFIX]   (default: $HOME/.local)
  [2]
