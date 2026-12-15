#!/bin/sh
# Install clozy from a release archive. Run it in the unpacked archive:
#   ./install.sh [PREFIX]
# PREFIX is $HOME/.local by default. The script copies the binaries of all
# platforms to PREFIX/share/clozy, so that `clozy build --target` can build
# for each of them. It puts a link to clozy of this system in PREFIX/bin.
# It replaces an earlier installation. To remove clozy:
#   rm -rf PREFIX/share/clozy PREFIX/bin/clozy
set -eu

die() {
    echo "install.sh: $*" >&2
    exit 1
}

if [ $# -gt 1 ] || [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
    echo "usage: ./install.sh [PREFIX]   (default: \$HOME/.local)" >&2
    exit 2
fi
prefix=${1:-$HOME/.local}

# The names of the platforms are those of `just dist`.
os=$(uname -s)
arch=$(uname -m)
case "$os-$arch" in
Linux-x86_64 | Linux-amd64) platform=linux-x86_64 ;;
Linux-aarch64 | Linux-arm64) platform=linux-aarch64 ;;
Darwin-arm64) platform=macos-arm64 ;;
Darwin-x86_64) platform=macos-x86_64 ;;
OpenBSD-arm64 | OpenBSD-aarch64) platform=openbsd-arm64 ;;
OpenBSD-amd64 | OpenBSD-x86_64) platform=openbsd-amd64 ;;
FreeBSD-arm64 | FreeBSD-aarch64) platform=freebsd-arm64 ;;
FreeBSD-amd64 | FreeBSD-x86_64) platform=freebsd-amd64 ;;
*) die "there is no clozy for $os on $arch" ;;
esac

src=$(cd "$(dirname "$0")" && pwd -P)/share/clozy
[ -x "$src/$platform/clozy" ] || die "$src has no $platform/clozy. Run the script in the unpacked archive."

share="$prefix/share/clozy"
bin="$prefix/bin"
mkdir -p "$prefix/share" "$bin"

# Copy to a new directory first, so a failed copy keeps the earlier installation.
new="$share.new.$$"
trap 'rm -rf "$new"' EXIT
mkdir "$new"
for dir in "$src"/*/; do
    dir=${dir%/}
    [ -f "$dir/clozy-rt" ] && cp -R "$dir" "$new/"
done
# A browser marks a download as quarantined, and macOS then stops the
# binaries, which have no signature from a known developer.
if [ "$os" = Darwin ]; then
    xattr -dr com.apple.quarantine "$new" 2>/dev/null || true
fi
rm -rf "$share"
mv "$new" "$share"
trap - EXIT

ln -sf "../share/clozy/$platform/clozy" "$bin/clozy"
echo "installed $bin/clozy ($platform), with the stubs of: $(cd "$share" && echo */ | tr -d /)"

case ":$PATH:" in
*":$bin:"*) ;;
*) echo "$bin is not in PATH. Add it, for example in your shell profile: export PATH=\"$bin:\$PATH\"" ;;
esac
