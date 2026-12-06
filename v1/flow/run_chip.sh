#!/bin/sh
# Chip flow with extra LibreLane arguments, for partial runs while debugging:
#   flow/run_chip.sh <run tag> [librelane arguments ...]
#   flow/run_chip.sh c1 --overwrite --to OpenROAD.PadRing     start fresh, stop after the pad ring
#   flow/run_chip.sh c1 --from OpenROAD.GeneratePDN --to OpenROAD.GeneratePDN
# The run directory stays in the VM between calls; the log and the run directory (without
# databases) are copied back each time. A full run is flow/run.sh <tag> chip.json.
set -e
cd "$(dirname "$0")/.."
TAG="$1"; shift
scripts/vm.sh "cd flow && PYTHONPATH=/eth/flow librelane --pdk-root /pdk --pdk sky130A --run-tag $TAG $* chip.json > $TAG.log 2>&1; tail -25 $TAG.log" \
    "flow/$TAG.log" "--exclude=*.odb --exclude=*.pickle* --exclude=*.pnl.v --exclude=tmp flow/runs/$TAG"
