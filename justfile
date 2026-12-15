# Tasks for clozy. Run `just` to list them. Needs the nix dev shell (zig, just).

set shell := ["bash", "-euo", "pipefail", "-c"]

# Where size and archive put what they make.
out := "out"

[private]
default:
    @just --list

# Build clozy and clozy-rt into zig-out/bin.
[group('build')]
build:
    zig build

# Print the version string computed from build.zig.zon (and git for -dev).
[group('build')]
version:
    @zig build version

# On Linux the binaries are static (musl), so a packed program needs nothing
# on the target system.
[doc('Build small optimized binaries into zig-out/bin.')]
[group('build')]
release:
    zig build -Doptimize=ReleaseSmall {{ if os() == "linux" { "-Dtarget=native-linux-musl" } else { "" } }}

# Remove the build caches, the fetched dependencies, and everything that
# the tasks make.
[group('build')]
clean:
    find . -name __pycache__ -type d -prune -exec rm -rf {} +
    rm -rf .zig-cache zig-pkg zig-out dist .pytest_cache .ruff_cache .venv {{ out }}

# Run the Zig unit tests.
[group('test')]
test:
    zig build test --summary all

# pytest runs the files in parallel. One test:
# uv run prysk tests/lang/json.t (add -i to accept new output).
[doc('Run the prysk tests in tests/cli/ and tests/lang/ against zig-out/bin/clozy, or the clozy named.')]
[group('test')]
test-cli clozy="":
    #!/usr/bin/env bash
    set -euo pipefail
    clozy="{{ clozy }}"
    if [[ -z "$clozy" ]]; then
        just build
        clozy=zig-out/bin/clozy
    fi
    [[ "$clozy" == /* ]] || clozy="$PWD/$clozy"
    CLOZY="$clozy" uv run pytest -q -n auto tests/cli tests/lang

# One pytest test for each namespace of the suite. Extra arguments go to
# pytest: just test-suite ../clojure-test-suite -k assoc
[doc('Run the clojure.core test suite (github.com/jank-lang/clojure-test-suite) with zig-out/bin/clozy.')]
[group('test')]
test-suite suite="../clojure-test-suite" *pytest_args="": build
    CLOZY="$PWD/zig-out/bin/clozy" CLOJURE_TEST_SUITE="$(cd {{ suite }} && pwd -P)" uv run pytest -q -n auto --tb=no -rN tests/suite {{ pytest_args }}

# Run a source file: just run examples/fib.clj
[group('run')]
run file *args: build
    zig-out/bin/clozy run {{ file }} {{ args }}

# Run every example.
[group('run')]
examples: build
    for f in examples/*.clj examples/namespaces/shapes/main.clj; do echo "== $f"; zig-out/bin/clozy run "$f" </dev/null; done

# Run the microbenchmarks: code, collections, exceptions and threads.
[group('measure')]
bench:
    zig build -Doptimize=ReleaseFast
    zig-out/bin/clozy run bench/micro.clj
    zig-out/bin/clozy run bench/control.clj

# Size of the runtime stub and of a packed hello-world, with ReleaseSmall.
[group('measure')]
size: release
    mkdir -p {{ out }}
    zig-out/bin/clozy build examples/hello-world.clj -o {{ out }}/hello-world
    wc -c zig-out/bin/clozy-rt {{ out }}/hello-world

# The platforms are in build.zig. Each gets dist/share/clozy/PLATFORM/clozy
# and dist/share/clozy/PLATFORM/clozy-rt, and dist/install.sh installs them.
# The archive has the same layout. `dist/install.sh PREFIX` installs from
# dist/. With the stubs of all platforms, clozy can pack a program for any
# of them:
# dist/share/clozy/macos-arm64/clozy build app.clj -o app --target freebsd-amd64
[doc('Cross-compile release binaries into dist/, for the platforms named or all of them.')]
[group('dist')]
dist *platforms:
    zig build dist --prefix dist {{ prepend("-Dplatforms=", platforms) }}

# The archive has clozy and clozy-rt of every platform, so one download can
# build programs for all of them. The binaries have much in common, so xz
# makes the archive a little larger than the files of one platform. Its
# install.sh installs them all and links clozy of the system into PATH.
[doc('Build all platforms and pack them into out/clozy-VERSION.tar.xz.')]
[group('dist')]
archive version="":
    #!/usr/bin/env bash
    set -euo pipefail
    version="{{ version }}"
    if [[ -n "$version" ]]; then
        zig build dist --prefix dist "-Dversion=$version"
    else
        version=$(zig build version)
        just dist
    fi
    name="clozy-$version"
    stage=$(mktemp -d)
    trap 'rm -rf "$stage"' EXIT
    mkdir "$stage/$name"
    cp -R dist/share dist/install.sh "$stage/$name/"
    mkdir -p {{ out }}
    tar -C "$stage" -cf - "$name" | xz -9 > "{{ out }}/$name.tar.xz"
    ls -l "{{ out }}/$name.tar.xz"

# install.sh takes $HOME/.local when PREFIX is empty.
[doc('Build all platforms and install them to PREFIX (default $HOME/.local).')]
[group('dist')]
install prefix="": dist
    dist/install.sh "{{ prefix }}"

# Update the flake inputs and show the resulting dev shell package changes.
[group('maintenance')]
flake-update-diff:
    #!/usr/bin/env bash
    set -euo pipefail
    system=$(nix eval --impure --raw --expr builtins.currentSystem)
    target=".#devShells.${system}.default"
    # Build the dev shell closure before and after updating, then diff the two.
    before=$(nix build --no-link --no-warn-dirty --print-out-paths "$target")
    # Three --quiet flags drop nix below warn level, hiding the "updating
    # lock file" notice; errors still print and still abort the recipe.
    nix flake update --no-warn-dirty --quiet --quiet --quiet
    after=$(nix build --no-link --no-warn-dirty --print-out-paths "$target")
    nix shell nixpkgs#nvd --command nvd diff "$before" "$after"
