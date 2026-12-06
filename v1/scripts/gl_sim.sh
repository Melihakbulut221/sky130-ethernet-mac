#!/bin/sh
# Gate-level simulation of the placed-and-routed netlist (functional cell models, unit delays):
# the functional test bench, then the scan chain test (vectors from scripts/scan_vectors.py).
# Run inside the container from the project root:  scripts/gl_sim.sh flow/runs/run1
set -e
RUN="${1:-flow/runs/run1}"
LIB=$(ls -d /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/verilog | head -1)
mkdir -p tb/out
iverilog -g2005 -DFUNCTIONAL -DUNIT_DELAY=#1 -o tb/out/sim_gl \
    tb/tb_eth_mac.v "$RUN/final/nl/eth_mac_top.nl.v" "$LIB/primitives.v" "$LIB/sky130_fd_sc_hd.v"
vvp -n tb/out/sim_gl | grep -E "RESULT|frames|MDIO|ERROR"
iverilog -g2005 -DFUNCTIONAL -DUNIT_DELAY=#1 -o tb/out/sim_scan \
    tb/tb_scan.v "$RUN/final/nl/eth_mac_top.nl.v" "$LIB/primitives.v" "$LIB/sky130_fd_sc_hd.v"
vvp -n tb/out/sim_scan | grep -E "RESULT|scan chains|ERROR"
