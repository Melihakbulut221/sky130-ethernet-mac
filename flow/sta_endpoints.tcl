# Slack of every timing endpoint, per clock group, for one corner (OpenSTA).
#   RUN=flow/runs/run1 CORNER=tt_025C_1v80 OUT=flow/sta sta -exit flow/sta_endpoints.tcl
set run    $::env(RUN)
set corner $::env(CORNER)
set out    $::env(OUT)
read_liberty [lindex [glob /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__$corner.lib] 0]
read_verilog $run/final/nl/eth_mac_top.nl.v
link_design eth_mac_top
source $out/env.tcl
read_sdc flow/eth.sdc
read_spef $run/final/spef/nom/eth_mac_top.nom.spef
file mkdir $out
report_checks -path_delay max -group_path_count 100000 -format end -digits 4 > $out/setup_$corner.rpt
report_checks -path_delay min -group_path_count 100000 -format end -digits 4 > $out/hold_$corner.rpt
report_clock_skew -setup -digits 4 > $out/skew_$corner.rpt
