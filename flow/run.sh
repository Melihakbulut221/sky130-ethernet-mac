#!/bin/sh
# RTL -> GDS with LibreLane on SKY130, inside the container:  flow/run.sh <run tag>
set -e
cd "$(dirname "$0")/.."
TAG="${1:-run1}"
scripts/vm.sh "cd flow && librelane --pdk-root /pdk --pdk sky130A --run-tag $TAG --overwrite config.json > $TAG.log 2>&1; tail -5 $TAG.log" \
    "flow/$TAG.log" "--exclude=*.odb --exclude=*.pickle* --exclude=*.pnl.v --exclude=tmp flow/runs/$TAG"
