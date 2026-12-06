#!/bin/sh
# RTL -> GDS with LibreLane on SKY130, inside the container:  flow/run.sh <run tag> [config]
# PYTHONPATH makes LibreLane find flow/librelane_plugin_eth (scan insertion step).
set -e
cd "$(dirname "$0")/.."
TAG="${1:-run1}"
CFG="${2:-config.json}"
scripts/vm.sh "python3 flow/prepare_sram.py && cd flow && PYTHONPATH=/eth/flow librelane --pdk-root /pdk --pdk sky130A --run-tag $TAG --overwrite $CFG > $TAG.log 2>&1; tail -5 $TAG.log" \
    "flow/$TAG.log" "--exclude=*.odb --exclude=*.pickle* --exclude=*.pnl.v --exclude=tmp flow/runs/$TAG"
