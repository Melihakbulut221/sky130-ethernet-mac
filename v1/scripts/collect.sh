#!/bin/sh
# Copy the results of a finished flow run into release/ and docs/reports/.
#   scripts/collect.sh flow/runs/<tag> [design-name]
set -e
RUN="$1"; D="${2:-eth_mac_top}"
F="$RUN/final"
mkdir -p release docs/reports
cp "$F/gds/$D.gds" "$F/def/$D.def" "$F/nl/$D.nl.v" "$F/metrics.json" release/
[ -f "$F/lef/$D.lef" ] && cp "$F/lef/$D.lef" release/
cp "$F/sdf/nom_tt_025C_1v80/${D}__nom_tt_025C_1v80.sdf" release/
STA=$(ls -d "$RUN"/*-openroad-stapostpnr | tail -1)
cp "$STA/summary.rpt" docs/reports/sta_summary.rpt
cp "$STA/max_ss_100C_1v60/checks.rpt" docs/reports/checks_max_ss_100C_1v60.rpt
cp "$STA/nom_tt_025C_1v80/power.rpt" docs/reports/power_nom_tt.rpt
cp "$RUN"/*-netgen-lvs/reports/lvs.netgen.rpt docs/reports/
cp "$RUN/resolved.json" docs/reports/flow_resolved_config.json
SCAN=$(ls "$RUN"/*-eth-scaninsert/scan_chains.json 2>/dev/null | tail -1)
[ -n "$SCAN" ] && cp "$SCAN" release/scan_chains.json
echo "collected $RUN"
