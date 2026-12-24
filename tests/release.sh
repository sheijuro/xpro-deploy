#!/bin/bash
# Non-destructive checks. Run with GNU coreutils and Bash on Linux.
set -euo pipefail
src=$(realpath "${1:-xpro.sh}")
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
cd "$root"
cp --version | head -n 1
bash -n "$src"
mkdir -p etc/nginx snapshot
path="$root/etc/nginx/test file"
snapshot="$root/snapshot"
printf 'original\n' > "$path"
chmod 640 "$path"
touch -d @1700000000 "$path"
before=$(stat -c '%a:%u:%g:%Y' "$path")
mapfile -t cmds < <(grep -F 'cp -a --parents' "$src")
[[ ${#cmds[@]} == 2 ]]
for cmd in "${cmds[@]}"; do
    (eval "$cmd")
    [[ $(stat -c '%a:%u:%g:%Y' "$snapshot$path") == "$before" ]]
    echo changed > "$path"
    chmod 600 "$path"
    cp -p -- "$snapshot$path" "$path"
    [[ $(cat "$path") == original && $(stat -c '%a:%u:%g:%Y' "$path") == "$before" ]]
done
sed -n '/^install_xpro() {$/,/^}$/p' "$src" > local.sh
XPRO_BIN="$root/xpro"
XPRO_VERSION=1.7.2
L() { echo "$2"; }
msg_ok() { :; }
msg_wrn() { exit 1; }
confirml() { return 0; }
# Invoke from a file, as BASH_SOURCE identifies the copy to install.
printf '\ninstall_xpro\n' >> local.sh
echo 'XPRO_VERSION="1.7.2"' > "$XPRO_BIN"
source local.sh
cmp local.sh "$XPRO_BIN"
grep -q XPRO_VERSION "$XPRO_BIN.bak"
[[ -x $XPRO_BIN ]]
echo "snapshot metadata, restore and local installation OK"
