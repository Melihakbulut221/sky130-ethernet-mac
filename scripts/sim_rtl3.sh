#!/bin/sh
# Stage-3 RTL simulation (inside the container):  sh scripts/sim_rtl3.sh [lines of log to show]
# TOP=eth_mac_top compiles the design alone (lint). DEFS=-DSHORT runs the short version of the
# test bench (the one used with annotated delays, scripts/sdf_sim.sh).
set -e
SRAM=$(ls /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v | head -1)
mkdir -p tb/out
python3 scripts/sram_model.py "$SRAM" tb/out/sram_model.v
TOP=${TOP:-tb_eth_mac3}
if [ "$TOP" = tb_eth_mac3 ]; then TB=tb/tb_eth_mac3.v; else TB=; fi
iverilog -g2005 -Wall $DEFS -s $TOP -o tb/out/sim_rtl3 $TB tb/cells_stub.v rtl3/*.v tb/out/sram_model.v 2>&1 | grep -v "timescale\|sorry:\|sram_model.v" | head -60 || true
[ "$TOP" = tb_eth_mac3 ] || exit 0
vvp -n tb/out/sim_rtl3 > tb/out/sim_rtl3.log 2>&1 || true
grep -v "WARNING: Writing and reading" tb/out/sim_rtl3.log | head -${1:-60}
