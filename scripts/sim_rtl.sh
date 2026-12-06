#!/bin/sh
# RTL simulation (inside the container, from the project root):  sh scripts/sim_rtl.sh
set -e
SRAM=$(ls /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v | head -1)
mkdir -p tb/out
python3 scripts/sram_model.py "$SRAM" tb/out/sram_model.v
iverilog -g2005 -Wall -o tb/out/sim_rtl tb/tb_eth_mac.v tb/cells_stub.v rtl/*.v tb/out/sram_model.v 2>&1 | grep -v "timescale\|implicit\|sorry:" | head -40 || true
vvp -n tb/out/sim_rtl > tb/out/sim_rtl.log 2>&1 || true
grep -v "WARNING: Writing and reading" tb/out/sim_rtl.log | head -${1:-60}
grep -c "WARNING: Writing and reading" tb/out/sim_rtl.log || true
