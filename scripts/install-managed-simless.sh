#!/bin/zsh
# Install the matching Simless command, runtime and build templates together.
# The old launcher remains available for rollback inside the installation.
set -euo pipefail

source_dir="${1:?Pass the path to the managed Simless source tree.}"
binary="$source_dir/.build/release/simless"
test -f "$source_dir/Runtime/RedlineHost.swift"
test -f "$source_dir/Templates/ManagedHost.c"
test "$("$binary" redline-version)" = redline-pool-v1
target="$HOME/.local/bin/simless"
root="$HOME/.local/share/redline"
mkdir -p "$root" "$HOME/.local/bin"
install="$(mktemp -d "$root/simless.XXXXXXXX")"
mkdir -p "$install/bin"
cp -p "$binary" "$install/bin/simless"
for name in Runtime Agent Templates LICENSE LICENSES NOTICE; do
    ditto "$source_dir/$name" "$install/$name"
done
test "$("$install/bin/simless" redline-version)" = redline-pool-v1
if [[ -L "$target" ]]; then
    readlink "$target" > "$install/previous-link"
elif [[ -f "$target" ]]; then
    cp -p "$target" "$install/previous"
elif [[ -e "$target" ]]; then
    echo "The Simless command path is not a regular file or link." >&2
    exit 1
fi
ln -s "$install/bin/simless" "$install/launcher"
mv -fh "$install/launcher" "$target"
test "$("$target" redline-version)" = redline-pool-v1
