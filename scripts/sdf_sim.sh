#!/bin/sh
# Gate-level simulation with the delays of the layout: the cell and wire delays that the
# sign-off timing analysis wrote for one corner (SDF) are annotated onto the timing models
# of the cells, and the short version of the test bench runs gigabit traffic through the
# netlist (transmit, receive, both at once, checksum offload, counters, MDIO).
# Run inside the container from the project root:
#   sh scripts/sdf_sim.sh flow/runs/<tag> [corner]      (default corner: max_ss_100C_1v60)
# NL and SDF select other files, TB another test bench.
#
# What this does and does not show: every path runs with its own delay, so a path that is
# too slow or a race between a clock and a data wire makes the test fail. Icarus Verilog
# does not evaluate the timing checks of the cells (setup, hold, pulse width): those are
# the job of the timing analysis. The memory macros use the delays of their own model.
# The simulator reads the delay file for about ten minutes before the test starts; the test
# itself takes about as long.
set -e
RUN="${1:-flow/runs/run1}"
CORNER="${2:-max_ss_100C_1v60}"
TB="${TB:-tb/tb_eth_mac3.v}"
NL="${NL:-$RUN/final/nl/eth_mac_top.nl.v}"
SDF="${SDF:-$RUN/final/sdf/$CORNER/eth_mac_top__$CORNER.sdf}"
LIB=$(ls -d /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/verilog | head -1)
SRAM=$(ls /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v | head -1)
TOP=$(basename "$TB" .v)
mkdir -p tb/out
python3 scripts/sram_model.py "$SRAM" tb/out/sram_model.v
# names, cells without a function and wire delays: see scripts/sdf_netlist.py
rm -f tb/out/sim_sdf_nl.v tb/out/sim_sdf.sdf
python3 scripts/sdf_netlist.py "$NL" "$SDF" tb/out/sim_sdf_nl.v tb/out/sim_sdf.sdf > tb/out/sim_sdf_$CORNER.log 2>&1 \
    || { cat tb/out/sim_sdf_$CORNER.log; exit 1; }
cat tb/out/sim_sdf_$CORNER.log
NL=tb/out/sim_sdf_nl.v; SDF=tb/out/sim_sdf.sdf
# -s: only the test bench is a root (the library holds cells that do not elaborate alone)
iverilog -g2005 -gspecify -DGL -DSHORT "-DSDF_FILE=\"$SDF\"" -s "$TOP" -o tb/out/sim_sdf \
    "$TB" "$NL" tb/out/sram_model.v "$LIB/primitives.v" "$LIB/sky130_fd_sc_hd.v" > tb/out/sim_sdf_compile.log 2>&1 \
    || { grep -v "Timing checks\|Choosing typ" tb/out/sim_sdf_compile.log | head -20; exit 1; }
echo "corner $CORNER"
vvp -n tb/out/sim_sdf >> tb/out/sim_sdf_$CORNER.log 2>&1 || true
echo "messages of the delay annotation: $(grep -c "SDF WARNING\|SDF ERROR\|VPI error" tb/out/sim_sdf_$CORNER.log || true)"
grep -E "RESULT|frames|gap|latest edge|ERROR|FAIL" tb/out/sim_sdf_$CORNER.log | head -20
