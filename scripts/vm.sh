#!/bin/sh
# Run a command inside the LibreLane container (Lima VM), with this project copied to ~/eth.
#   scripts/vm.sh '<command>' [path-to-copy-back ...]
# Environment: LIMACTL, LIMA_HOME, LIMA_VM, ETH_IMAGE. On a Linux host with a container
# runtime, run the same command in the image directly instead.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${LIMACTL:=$ROOT/../gpu_sky130/tools/lima/bin/limactl}"
: "${LIMA_VM:=gpu}"
: "${ETH_IMAGE:=ghcr.io/librelane/librelane:3.0.17}"
export LIMA_HOME="${LIMA_HOME:-$HOME/.lima-gpu}"
CMD="$1"; shift
vm() { "$LIMACTL" shell --workdir /tmp "$LIMA_VM" -- bash -lc "$1"; }
COPYFILE_DISABLE=1 tar --no-xattrs -C "$ROOT" --exclude ./flow/runs --exclude ./.git --exclude '._*' -cf - . \
  | vm 'mkdir -p ~/eth ~/pdk && tar -C ~/eth -xf -'
vm "nerdctl run --rm -v \$HOME/eth:/eth -v \$HOME/pdk:/pdk -w /eth $ETH_IMAGE sh -c '$CMD'"
for p in "$@"; do
  vm "tar -C ~/eth -cf - $p" | tar -C "$ROOT" -xf -
done
