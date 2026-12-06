// Gate-level simulation of the padded chip (eth_chip) with the core test benches.
//
//   * behavioural stand-ins for the sky130_ef_io cells (the PDK models of the pads need the
//     whole sky130_fd_io switch-level library and all supplies; too heavy for this check),
//   * a shim named eth_mac_top with the port list of the core, so that tb_eth_mac.v and
//     tb_scan.v drive the chip through its pads without being changed.
//
// What the pad model checks: a pad only works when its static control pins are tied the way
// rtl/eth_chip.v ties them (ENABLE_H, ENABLE_VDDIO, HLD_H_N high; DM = 001 for an input,
// 110 for an output). A wrong tie shows up as a stuck or x signal in the test bench.
// What it does not model: supplies, power-up sequencing, levels, delays, drive strength.
`timescale 1ns/1ps
`default_nettype none

module sky130_ef_io__gpiov2_pad_wrapped (
    inout  wire       PAD,
    output wire       IN, IN_H,
    input  wire       OUT, OE_N, INP_DIS,
    input  wire [2:0] DM,
    input  wire       SLOW, VTRIP_SEL, IB_MODE_SEL, HLD_OVR,
    input  wire       ANALOG_EN, ANALOG_SEL, ANALOG_POL,
    input  wire       ENABLE_VDDIO, ENABLE_H, HLD_H_N, ENABLE_VDDA_H,
    input  wire       ENABLE_INP_H, ENABLE_VSWITCH_H,
    output wire       TIE_HI_ESD, TIE_LO_ESD,
    inout  wire       PAD_A_NOESD_H, PAD_A_ESD_0_H, PAD_A_ESD_1_H,
    inout  wire       AMUXBUS_A, AMUXBUS_B,
    inout  wire       VSSA, VDDA, VSWITCH, VDDIO_Q, VCCHIB, VDDIO, VCCD, VSSIO, VSSD, VSSIO_Q
);
    assign TIE_HI_ESD = 1'b1;
    assign TIE_LO_ESD = 1'b0;
    wire on      = ENABLE_H & ENABLE_VDDIO & HLD_H_N;     // powered up, not in hold
    wire drive   = on & ~OE_N;
    wire pushpul = (DM == 3'b110);
    wire hiz     = (DM == 3'b000) | (DM == 3'b001);       // output stage off
    assign PAD  = !drive ? 1'bz : pushpul ? OUT : hiz ? 1'bz : 1'bx;   // other modes: not modelled
    assign IN   = (on === 1'b1 && INP_DIS === 1'b0 && DM != 3'b000) ? PAD : 1'b0;
    assign IN_H = IN;
endmodule

`define CHIP_SUPPLY_PAD(NAME, PADPIN) \
module NAME (inout wire AMUXBUS_A, AMUXBUS_B, VSSA, VDDA, VSWITCH, VDDIO_Q, VCCHIB, VDDIO, \
             VCCD, VSSIO, VSSD, VSSIO_Q, PADPIN); \
endmodule

`CHIP_SUPPLY_PAD(sky130_ef_io__vccd_lvc_clamped_pad,  VCCD_PAD)
`CHIP_SUPPLY_PAD(sky130_ef_io__vssd_lvc_clamped_pad,  VSSD_PAD)
`CHIP_SUPPLY_PAD(sky130_ef_io__vddio_hvc_clamped_pad, VDDIO_PAD)
`CHIP_SUPPLY_PAD(sky130_ef_io__vssio_hvc_clamped_pad, VSSIO_PAD)
`CHIP_SUPPLY_PAD(sky130_ef_io__vdda_hvc_clamped_pad,  VDDA_PAD)
`CHIP_SUPPLY_PAD(sky130_ef_io__vssa_hvc_clamped_pad,  VSSA_PAD)
// ring-only cells (corner, bus slices, connect slices): the netlist lists them, no function
`CHIP_SUPPLY_PAD(sky130_ef_io__corner_pad,            unused)
`CHIP_SUPPLY_PAD(sky130_ef_io__com_bus_slice_1um,     unused)
`CHIP_SUPPLY_PAD(sky130_ef_io__com_bus_slice_5um,     unused)
`CHIP_SUPPLY_PAD(sky130_ef_io__com_bus_slice_10um,    unused)
`CHIP_SUPPLY_PAD(sky130_ef_io__com_bus_slice_20um,    unused)
`CHIP_SUPPLY_PAD(sky130_ef_io__connect_vcchib_vccd_and_vswitch_vddio_slice_20um, unused)

// The chip seen with the ports of the core.
module eth_mac_top (
    input  wire       clk,
    input  wire       rst_n,
    input  wire [7:0] tx_data,
    input  wire       tx_valid,
    input  wire       tx_last,
    output wire       tx_ready,
    output wire [7:0] rx_data,
    output wire       rx_valid,
    output wire       rx_last,
    output wire       rx_err,
    input  wire       rx_ready,
    input  wire [3:0] cfg_addr,
    input  wire [7:0] cfg_wdata,
    input  wire       cfg_we,
    output wire [7:0] cfg_rdata,
    input  wire       mii_tx_clk,
    output wire [3:0] mii_txd,
    output wire       mii_tx_en,
    output wire       mii_tx_er,
    input  wire       mii_rx_clk,
    input  wire [3:0] mii_rxd,
    input  wire       mii_rx_dv,
    input  wire       mii_rx_er,
    output wire       mdc,
    input  wire       mdio_i,
    output wire       mdio_o,
    output wire       mdio_oe,
    input  wire       scan_en,
    input  wire       test_mode
);
    // MDIO is one wire on the board. The test bench is the PHY: it drives mdio_i whenever the
    // chip does not drive. Whether the chip drives is read at the pad (OE_N of pad_mdio).
    wire mdio;
    assign mdio_oe = ~chip.pad_mdio.OE_N;
    assign mdio_o  = mdio;
    assign mdio    = mdio_oe ? 1'bz : mdio_i;

    eth_chip chip (
        .clk(clk), .rst_n(rst_n),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_last(tx_last), .tx_ready(tx_ready),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_last(rx_last), .rx_err(rx_err),
        .rx_ready(rx_ready),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata), .cfg_we(cfg_we), .cfg_rdata(cfg_rdata),
        .mii_tx_clk(mii_tx_clk), .mii_txd(mii_txd), .mii_tx_en(mii_tx_en), .mii_tx_er(mii_tx_er),
        .mii_rx_clk(mii_rx_clk), .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv), .mii_rx_er(mii_rx_er),
        .mdc(mdc), .mdio(mdio),
        .scan_en(scan_en), .test_mode(test_mode)
    );
endmodule
`default_nettype wire
