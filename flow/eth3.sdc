# Timing constraints for eth_mac_top.
#   clk          host clock, 50 MHz
#   gmii_tx_clk  MII TX_CLK from the PHY, 25 MHz at 100 Mbit/s (2.5 MHz at 10 Mbit/s)
#   clk125       125 MHz reference for gigabit; leaves the chip again as gmii_gtx_clk
#   gmii_rx_clk  RX_CLK from the PHY: 125 MHz with GMII, 25 MHz with MII. Constrained for
#                GMII, which is the tighter case in period, setup and hold.
create_clock -name clk         -period 20.0 [get_ports clk]
create_clock -name gmii_tx_clk -period 40.0 [get_ports gmii_tx_clk]
create_clock -name clk125      -period 8.0  [get_ports clk125]
create_clock -name gmii_rx_clk -period 8.0  [get_ports gmii_rx_clk]
# The transmit clock is gmii_tx_clk or clk125, selected by a static multiplexer.
create_generated_clock -name gtx_clk -source [get_ports clk125] -master_clock clk125 \
    -divide_by 1 [get_ports gmii_gtx_clk]

# Every crossing goes through a Gray-pointer FIFO or a synchronizer; the two transmit clocks
# never run the logic at the same time.
set_clock_groups -asynchronous -group clk -group gmii_tx_clk -group {clk125 gtx_clk} -group gmii_rx_clk

set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } {
    set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design]
}
if { [info exists ::env(MAX_CAPACITANCE_CONSTRAINT)] } {
    set_max_capacitance $::env(MAX_CAPACITANCE_CONSTRAINT) [current_design]
}

# Host side (AXI4-Stream, APB, both on clk): the other chip gets 14 ns of the 20 ns cycle on inputs, 6 ns on outputs.
set host_in  [get_ports {s_axis_tdata[*] s_axis_tkeep[*] s_axis_tlast s_axis_tvalid s_axis_tuser[*] m_axis_tready paddr[*] psel penable pwrite pwdata[*]}]
set host_out [get_ports {s_axis_tready m_axis_tdata[*] m_axis_tkeep[*] m_axis_tlast m_axis_tvalid m_axis_tuser[*] prdata[*] pready irq pps mdc mdio_o mdio_oe}]
set_input_delay  -clock clk -max 6.0 $host_in
set_input_delay  -clock clk -min 1.0 $host_in
set_output_delay -clock clk -max 6.0 $host_out
set_output_delay -clock clk -min 0.0 $host_out

# Receive, GMII (IEEE 802.3 35.5.2.3): RXD, RX_DV, RX_ER are valid from 2.0 ns before to
# 0 ns after the rising edge of RX_CLK at this chip's pins. MII (22.3.2) gives 10 ns on
# both sides of a 40 ns clock and is covered by this.
# The pins are sampled by rx_io (eth_util.v) on a short clock path of its own; the second
# stage there works on the falling edge, so those paths get half a period.
set phy_in [get_ports {gmii_rxd[*] gmii_rx_dv gmii_rx_er}]
set_input_delay -clock gmii_rx_clk -max 6.0 $phy_in
set_input_delay -clock gmii_rx_clk -min 0.0 $phy_in

# Transmit, GMII (35.5.2.2): TXD, TX_EN, TX_ER must be valid 2.5 ns before and 0.5 ns after the
# rising edge of GTX_CLK, measured at this chip's pins.
# Transmit, MII (22.3.1): the signals must appear 0 to 25 ns after the rising edge of TX_CLK,
# measured at the PHY; 15 ns are left for this chip.
set phy_out [get_ports {gmii_txd[*] gmii_tx_en gmii_tx_er}]
set_output_delay -clock gtx_clk     -max 2.5  $phy_out
set_output_delay -clock gtx_clk     -min -0.5 $phy_out
set_output_delay -clock gmii_tx_clk -max 15.0 -add_delay $phy_out
set_output_delay -clock gmii_tx_clk -min 0.0  -add_delay $phy_out

# Asynchronous inputs: reset goes through reset synchronizers; MDIO, COL and CRS through
# two-flop synchronizers.
set_false_path -from [get_ports rst_n]
set_false_path -from [get_ports {mdio_i gmii_col gmii_crs}]

# Test pins: static during normal operation, slow during scan test.
set_false_path -from [get_ports {scan_en test_mode}]

set clk_ports  [get_ports {clk gmii_tx_clk clk125 gmii_rx_clk}]
set data_ports [get_ports {rst_n scan_en test_mode mdio_i gmii_col gmii_crs s_axis_tdata[*] s_axis_tkeep[*] s_axis_tlast s_axis_tvalid s_axis_tuser[*] m_axis_tready paddr[*] psel penable pwrite pwdata[*] gmii_rxd[*] gmii_rx_dv gmii_rx_er}]
if { ![info exists ::env(SYNTH_CLK_DRIVING_CELL)] } {
    set ::env(SYNTH_CLK_DRIVING_CELL) $::env(SYNTH_DRIVING_CELL)
}
set_driving_cell -lib_cell [lindex [split $::env(SYNTH_DRIVING_CELL) "/"] 0] \
    -pin [lindex [split $::env(SYNTH_DRIVING_CELL) "/"] 1] $data_ports
set_driving_cell -lib_cell [lindex [split $::env(SYNTH_CLK_DRIVING_CELL) "/"] 0] \
    -pin [lindex [split $::env(SYNTH_CLK_DRIVING_CELL) "/"] 1] $clk_ports
set_load [expr $::env(OUTPUT_CAP_LOAD) / 1000.0] [all_outputs]

set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [all_clocks]
set_clock_transition  $::env(CLOCK_TRANSITION_CONSTRAINT)  [all_clocks]
set_timing_derate -early [expr 1 - $::env(TIME_DERATING_CONSTRAINT) / 100.0]
set_timing_derate -late  [expr 1 + $::env(TIME_DERATING_CONSTRAINT) / 100.0]

if { [info exists ::env(OPENLANE_SDC_IDEAL_CLOCKS)] && $::env(OPENLANE_SDC_IDEAL_CLOCKS) } {
    unset_propagated_clock [all_clocks]
} else {
    set_propagated_clock [all_clocks]
}
