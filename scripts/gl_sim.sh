#!/bin/sh
# Gate-level simulation of the placed-and-routed netlist (functional cell models, unit delays,
# the PDK's SRAM model): the functional test bench, then the scan chain test (vectors from
# scripts/scan_vectors.py).
# Run inside the container from the project root:  sh scripts/gl_sim.sh flow/runs/<tag>
# TB and SCAN_TB select other test benches (defaults: tb/tb_eth_mac.v, tb/tb_scan.v), NL
# another netlist file, UD the delay of every cell (default #0.05, that is 50 ps: the
# gigabit tests need paths of some tens of cells to fit into 8 ns).
# PAT_TB (for example tb/tb_scan_pat3.v) adds the scan pattern test of scripts/fault_sim.py;
# STEPS picks the parts to run (default "func scan", and "pat" when PAT_TB is set).
set -e
RUN="${1:-flow/runs/run1}"
TB="${TB:-tb/tb_eth_mac.v}"
NL="${NL:-$RUN/final/nl/eth_mac_top.nl.v}"
UD="${UD:-#0.05}"
SCAN_TB="${SCAN_TB:-tb/tb_scan.v}"
STEPS="${STEPS:-func scan${PAT_TB:+ pat}}"
LIB=$(ls -d /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/verilog | head -1)
SRAM=$(ls /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v | head -1)
mkdir -p tb/out
python3 scripts/sram_model.py "$SRAM" tb/out/sram_model.v
run() {   # <test bench> <output> <pattern of the lines to show>
    iverilog -g2005 -DGL -DFUNCTIONAL "-DUNIT_DELAY=$UD" -o "$2" \
        "$1" "$NL" tb/out/sram_model.v "$LIB/primitives.v" "$LIB/sky130_fd_sc_hd.v"
    vvp -n "$2" | grep -E "$3"
}
case "$STEPS" in *func*) run "$TB" tb/out/sim_gl "RESULT|frames|gap|ERROR" ;; esac
case "$STEPS" in *scan*) run "$SCAN_TB" tb/out/sim_scan "RESULT|scan chains|ERROR" ;; esac
case "$STEPS" in *pat*)  run "$PAT_TB" tb/out/sim_pat "RESULT|scan patterns|fault checks|ERROR" ;; esac
