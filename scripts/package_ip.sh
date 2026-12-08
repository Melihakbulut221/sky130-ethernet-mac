#!/bin/sh
# Add what an integrator of the hard macro needs to release/<name>/ip/ (run after collect.sh):
# the timing model of the block at every sign-off corner, delays and extracted wires, the
# constraints, the extracted netlist for LVS, and the production test patterns with their
# coverage report. The reports of the checks go to docs/reports/<name>/.
#   scripts/package_ip.sh flow/runs/<tag> <name> [design-name]
# PAT is the prefix fault_sim.py was run with (default scan3). Files that have not been
# produced yet are skipped with a note, so the script can be run again after each check.
set -e
RUN="$1"; NAME="$2"; D="${3:-eth_mac_top}"; PAT="${PAT:-scan3}"
[ -n "$NAME" ] || { echo "usage: scripts/package_ip.sh flow/runs/<tag> <name> [design]"; exit 1; }
F="$RUN/final"
IP="release/$NAME/ip"; REP="docs/reports/$NAME"
mkdir -p "$IP/lib" "$IP/sdf" "$IP/spef" "$REP"
pack() { gzip -9 -n -c "$1" > "$2"; }
opt() {   # copy if it exists
    if [ -f "$1" ]; then cp "$1" "$2"; else echo "  not there yet: $1"; fi
}

for c in "$F"/lib/*; do cp "$c/${D}__$(basename "$c").lib" "$IP/lib/"; done
for c in max_ss_100C_1v60 nom_tt_025C_1v80 min_ff_n40C_1v95; do
    pack "$F/sdf/$c/${D}__$c.sdf" "$IP/sdf/${D}__$c.sdf.gz"
done
for c in min nom max; do pack "$F/spef/$c/$D.$c.spef" "$IP/spef/$D.$c.spef.gz"; done
cp "$F/sdc/$D.sdc" "$IP/"
pack "$F/spice/$D.spice" "$IP/$D.spice.gz"
rm -f "release/$NAME/${D}__nom_tt_025C_1v80.sdf"      # the compressed copy in ip/sdf replaces it

opt "tb/vec/${PAT}_pat.txt.gz" "$IP/scan_patterns.txt.gz"
opt "tb/out/${PAT}_faults.txt" "$IP/scan_faults.txt"
opt "tb/out/cdc_check.txt" "$REP/cdc_check.txt"
for c in max_ss_100C_1v60 min_ff_n40C_1v95; do
    L="tb/out/sim_sdf_$c.log"
    if [ -f "$L" ]; then
        { echo "simulation of the routed netlist with the delays of corner $c"; echo
          grep -c "SDF WARNING\|SDF ERROR\|VPI error" "$L" | { read n; echo "messages of the delay annotation: $n"; }
          grep "^sdf_netlist:\|latest edge\|frames on the line\|RESULT" "$L"; } > "$REP/sim_sdf_$c.txt"
    else echo "  not there yet: $L"; fi
done
du -sh "$IP" | { read s d; echo "packaged $RUN -> $d ($s)"; }
