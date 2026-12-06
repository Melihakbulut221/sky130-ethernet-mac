#!/bin/sh
# Copy the results of a finished flow run into release/<name>/ and docs/reports/<name>/.
#   scripts/collect.sh flow/runs/<tag> <name> [design-name]
# <name> is the version the run belongs to (v1.1, chip, v2, v3). Layout files above 50 MB are
# stored compressed (gzip), so that every file stays below the 100 MB limit of GitHub.
set -e
RUN="$1"; NAME="$2"; D="${3:-eth_mac_top}"
[ -n "$NAME" ] || { echo "usage: scripts/collect.sh flow/runs/<tag> <name> [design]"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
F="$RUN/final"
REL="release/$NAME"; REP="docs/reports/$NAME"
mkdir -p "$REL" "$REP"
put() {   # copy, compressed when large
    if [ "$(wc -c < "$1")" -gt 50000000 ]; then gzip -9 -c "$1" > "$REL/$(basename "$1").gz"
    else cp "$1" "$REL/"; fi
}
put "$F/gds/$D.gds"
put "$F/def/$D.def"
cp "$F/nl/$D.nl.v" "$F/metrics.json" "$REL/"
[ -f "$F/lef/$D.lef" ] && cp "$F/lef/$D.lef" "$REL/"
put "$F/sdf/nom_tt_025C_1v80/${D}__nom_tt_025C_1v80.sdf"
STA=$(ls -d "$RUN"/*-openroad-stapostpnr | tail -1)
cp "$STA/summary.rpt" "$REP/sta_summary.rpt"
cp "$STA/max_ss_100C_1v60/checks.rpt" "$REP/checks_max_ss_100C_1v60.rpt"
cp "$STA/nom_tt_025C_1v80/power.rpt" "$REP/power_nom_tt.rpt"
cp "$(ls "$RUN"/*-netgen-lvs/reports/lvs.netgen.rpt | tail -1)" "$REP/"
cp "$RUN/resolved.json" "$REP/flow_resolved_config.json"
SCAN=$(ls "$RUN"/*-eth-scaninsert/scan_chains.json 2>/dev/null | tail -1)
[ -n "$SCAN" ] && cp "$SCAN" "$REL/scan_chains.json"
python3 "$HERE/summary.py" "$RUN" --md > "$REP/summary.md"
{
    for c in max_ss_100C_1v60 nom_tt_025C_1v80; do python3 "$HERE/timing_by_reg.py" "$RUN" $c max 1.0; done
    python3 "$HERE/timing_by_reg.py" "$RUN" max_ff_n40C_1v95 min 0.2
    python3 "$HERE/timing_by_reg.py" "$RUN" max_ss_100C_1v60 min 0.2
} > "$REP/tightest_paths.txt" 2>/dev/null || true
python3 "$HERE/checks_by_driver.py" "$RUN" > "$REP/slew_cap_by_driver.txt" 2>/dev/null || true
echo "collected $RUN -> $REL, $REP"
