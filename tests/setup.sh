# Sourced by every prysk test, in tests/cli and tests/lang. CLOZY names the binary under test, so the same
# tests run against zig-out/bin/clozy and against a release binary.

# Without CLOZY, test the build in this tree, so a plain prysk run works.
: "${CLOZY:=$(cd "$TESTDIR/../.." && pwd -P)/zig-out/bin/clozy}"

if [ ! -x "${CLOZY:-}" ]; then
    echo "CLOZY must name the clozy binary to test" >&2
    exit 1
fi

# Put the directory of the binary ahead of PATH, not a link to it: build
# finds clozy-rt next to clozy.
PATH="$(dirname "$CLOZY"):$PATH"

# within SECONDS COMMAND...: run the command, and kill it if it runs longer.
# The exit code is that of the command, or 143 when it was killed. Runs in a
# subshell so duplicating/closing fd 3 never touches the caller shell's stdin
# (macOS /bin/sh aborts with SIGABRT on `exec 3<&-` under `sh -`). The command
# gets standard input through fd 3: without job control, sh gives a background
# command /dev/null as its input.
within() (
    _limit=$1
    shift
    exec 3<&0
    "$@" <&3 3<&- &
    _pid=$!
    (
        sleep "$_limit"
        kill "$_pid" 2>/dev/null
    ) </dev/null >/dev/null 2>&1 3<&- &
    _watchdog=$!
    wait "$_pid"
    _code=$?
    kill "$_watchdog" 2>/dev/null
    wait "$_watchdog" 2>/dev/null
    exit "$_code"
)
