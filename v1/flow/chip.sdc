# Timing constraints for eth_chip: eth.sdc moved out to the pad pins.
# Same three clocks and the same I/O budgets as the core; the pads (PAD -> IN, OUT -> PAD) and
# the wires between the pad ring and the core are now inside the budget.
#   clk         host clock, 50 MHz
#   mii_tx_clk  from the PHY, 25 MHz at 100 Mbit/s (2.5 MHz at 10 Mbit/s)
#   mii_rx_clk  from the PHY, 25 MHz, recovered from the line
create_clock -name clk        -period 20.0 [get_ports clk]
create_clock -name mii_tx_clk -period 40.0 [get_ports mii_tx_clk]
create_clock -name mii_rx_clk -period 40.0 [get_ports mii_rx_clk]

# Every crossing goes through a Gray-pointer FIFO or a synchronizer.
set_clock_groups -asynchronous -group clk -group mii_tx_clk -group mii_rx_clk

set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } {
    set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design]
}
if { [info exists ::env(MAX_CAPACITANCE_CONSTRAINT)] } {
    set_max_capacitance $::env(MAX_CAPACITANCE_CONSTRAINT) [current_design]
}

# Host side: the other chip gets 14 ns of the 20 ns cycle on inputs, 6 ns on outputs.
# mdio is the one bidirectional pad: mdio_o and mdio_oe both end there.
set host_in  [get_ports {tx_data[*] tx_valid tx_last rx_ready cfg_addr[*] cfg_wdata[*] cfg_we}]
set host_out [get_ports {tx_ready rx_data[*] rx_valid rx_last rx_err cfg_rdata[*] mdc mdio}]
set_input_delay  -clock clk -max 6.0 $host_in
set_input_delay  -clock clk -min 1.0 $host_in
# 2.5 ns, not the 6 ns of the core block: at the slow corner the clock pad, the clock tree and
# the output pad into 10 pF take 16.9 of the 20 ns.
set_output_delay -clock clk -max 2.5 $host_out
set_output_delay -clock clk -min 0.0 $host_out

# MII receive (IEEE 802.3 22.3.2): RXD, RX_DV, RX_ER are valid 10 ns before and
# 10 ns after the rising edge of RX_CLK.
set mii_in [get_ports {mii_rxd[*] mii_rx_dv mii_rx_er}]
set_input_delay -clock mii_rx_clk -max 30.0 $mii_in
set_input_delay -clock mii_rx_clk -min 10.0 $mii_in

# MII transmit (22.3.1): TXD, TX_EN, TX_ER must appear 0 to 25 ns after the
# rising edge of TX_CLK, measured at the PHY.
set mii_out [get_ports {mii_txd[*] mii_tx_en mii_tx_er}]
set_output_delay -clock mii_tx_clk -max 15.0 $mii_out
set_output_delay -clock mii_tx_clk -min 0.0  $mii_out

# Asynchronous inputs: reset goes through reset synchronizers, MDIO through a two-flop synchronizer.
set_false_path -from [get_ports rst_n]
set_false_path -from [get_ports mdio]

# Test pins: static during normal operation, slow during scan test.
set_false_path -from [get_ports {scan_en test_mode}]

# Board side of the pads. These two numbers are assumptions, not measurements:
# a 1 ns edge on every input pin and 10 pF (a short trace and one receiver) on every output pin.
set chip_inputs [get_ports {clk mii_tx_clk mii_rx_clk rst_n scan_en test_mode mdio tx_data[*] tx_valid tx_last rx_ready cfg_addr[*] cfg_wdata[*] cfg_we mii_rxd[*] mii_rx_dv mii_rx_er}]
set_input_transition 1.0 $chip_inputs
set_load 10.0 [all_outputs]

set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [all_clocks]
set_clock_transition  $::env(CLOCK_TRANSITION_CONSTRAINT)  [all_clocks]
set_timing_derate -early [expr 1 - $::env(TIME_DERATING_CONSTRAINT) / 100.0]
set_timing_derate -late  [expr 1 + $::env(TIME_DERATING_CONSTRAINT) / 100.0]

if { [info exists ::env(OPENLANE_SDC_IDEAL_CLOCKS)] && $::env(OPENLANE_SDC_IDEAL_CLOCKS) } {
    unset_propagated_clock [all_clocks]
} else {
    set_propagated_clock [all_clocks]
}
