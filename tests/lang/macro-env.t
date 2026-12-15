A macro sees the environment of the compiler, so a value can go into the
program when it is compiled.

  $ . "$TESTDIR/../setup.sh"
  $ cat > baked.clj <<'EOF'
  > (defmacro baked [] (or (getenv "CLOZY_TEST_VERSION") "none"))
  > (println (baked))
  > EOF
  $ CLOZY_TEST_VERSION=v7 clozy run baked.clj
  v7
  $ clozy run baked.clj
  none

A built program keeps the value that it was compiled with.

  $ CLOZY_TEST_VERSION=v8 clozy build baked.clj -o baked
  $ CLOZY_TEST_VERSION=v9 ./baked
  v8
