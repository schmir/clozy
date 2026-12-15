Standard input and output are a terminal. A thread reads lines while the
others go on. script(1) gives the program a terminal.

  $ . "$TESTDIR/../setup.sh"
  $ command -v script > /dev/null || exit 80
  $ case $(uname) in
  >     Darwin) run_in_tty() { script -q /dev/null "$@"; } ;;
  >     *) run_in_tty() { script -qec "$*" /dev/null; } ;;
  > esac

  $ (sleep 0.5; printf 'hello\n'; sleep 0.5; printf 'world\n'; sleep 0.5) |
  >     run_in_tty clozy run "$TESTDIR/../io/tty.clj" | tr -d '\r' | grep -E '^(tty|first|second)'
  tty? worker says 1249975000
  first line: hello
  second line: world
