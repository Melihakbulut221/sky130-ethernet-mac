# Constraints for placement, clock tree and routing: those of eth3.sdc, with the GMII transmit
# budget tightened by 0.7 ns and the hold requirement of the host inputs by 0.4 ns. The timing repair works on estimated wires; with the sign-off
# numbers it delayed TX_EN and TXD (to fix hold) until the setup side failed at the slow
# corner after routing. Sign-off runs on eth3.sdc itself.
source [file join [file dirname [info script]] eth3.sdc]

set phy_out [get_ports {gmii_txd[*] gmii_tx_en gmii_tx_er}]
set_output_delay -clock gtx_clk     -max 3.2  $phy_out
set_output_delay -clock gtx_clk     -min -0.5 $phy_out
set_output_delay -clock gmii_tx_clk -max 15.0 -add_delay $phy_out
set_output_delay -clock gmii_tx_clk -min 0.0  -add_delay $phy_out

# Host inputs: the hold repair sees the host clock tree shorter than it is after routing at the
# slow corner, so it gets 0.4 ns less than the 1.0 ns the other chip really holds its outputs.
set_input_delay -clock clk -min 0.6 $host_in

# Host outputs: 1.2 ns less than at sign-off. s_axis_tready comes from the fill level of the
# transmit queues through an adder and a comparator; with the sign-off budget the repair left
# it 0.3 ns short at the slow corner after routing.
set_output_delay -clock clk -max 7.2 $host_out
