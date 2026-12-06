#!/bin/sh
# Gate-level simulation of the padded chip (eth_chip): the same two test benches as
# scripts/gl_sim.sh, driving the chip through behavioural pad models (tb/chip_pads_sim.v).
# The scan vectors must come from the same run:  python3 scripts/scan_vectors.py <run>
# Run inside the container from the project root:  scripts/gl_sim_chip.sh flow/runs/c1 [netlist]
set -e
RUN="${1:-flow/runs/c1}"
NL="${2:-$RUN/final/nl/eth_chip.nl.v}"
LIB=$(ls -d /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/verilog | head -1)
mkdir -p tb/out
iverilog -g2005 -DFUNCTIONAL -DUNIT_DELAY=#1 -o tb/out/sim_chip_gl \
    tb/tb_eth_mac.v tb/chip_pads_sim.v "$NL" "$LIB/primitives.v" "$LIB/sky130_fd_sc_hd.v"
vvp -n tb/out/sim_chip_gl | grep -E "RESULT|frames|MDIO|ERROR"
iverilog -g2005 -DFUNCTIONAL -DUNIT_DELAY=#1 -o tb/out/sim_chip_scan \
    tb/tb_scan.v tb/chip_pads_sim.v "$NL" "$LIB/primitives.v" "$LIB/sky130_fd_sc_hd.v"
vvp -n tb/out/sim_chip_scan | grep -E "RESULT|scan chains|ERROR"
