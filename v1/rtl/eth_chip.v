// Chip-level top of the Ethernet MAC: eth_mac_top (the core, unchanged) inside a ring of
// SkyWater sky130_ef_io pads.
//
//   64 signal pads   sky130_ef_io__gpiov2_pad_wrapped (36 inputs, 27 outputs, 1 bidirectional)
//   20 supply pads   4 x (vccd, vssd, vddio, vssio) + 2 x (vdda, vssa)
//
//   side    signal pads
//   west    transmit stream (tx_*), cfg_we, cfg_addr
//   north   cfg_wdata, cfg_rdata
//   east    MII and MDIO
//   south   receive stream (rx_*), clk, rst_n, scan_en, test_mode
//
// How the gpiov2 control pins are tied (same scheme as the Caravel harness, without its
// power-on-reset cell):
//   * 3.3 V (VDDIO domain) pins take the pad's own ESD-protected tie outputs:
//       ENABLE_H, ENABLE_VDDA_H, HLD_H_N <- TIE_HI_ESD;  ENABLE_INP_H, ENABLE_VSWITCH_H <- TIE_LO_ESD
//   * 1.8 V pins take one sky130_fd_sc_hd__conb_1 per pad, placed in the core:
//       input   DM = 001, INP_DIS = 0, OE_N = 1
//       output  DM = 110 (strong push-pull), INP_DIS = 1, OE_N = 0
//       bidir   DM = 110, INP_DIS = 0, OE_N from the core
//       ENABLE_VDDIO = 1; VTRIP_SEL, IB_MODE_SEL, SLOW, HLD_OVR, ANALOG_* = 0
//   ENABLE_H is static high here; a product would drive it from a power-on-reset circuit in
//   the VDDIO domain so that the pads stay quiet while the supplies ramp.
//
// Supply nets exist only with USE_POWER_PINS (LibreLane defines it for the power-aware views).
// The ring buses are connected through the pads by abutment. VCCHIB and VSWITCH have no pad
// of their own: connect slices placed by flow/chip_pad.tcl short them to VCCD and VDDIO in
// metal, so they are the same nets here.
// The bond pad of every supply pad is a separate top-level port (vccd_n, vssio_w, ...).
`default_nettype none

`ifdef USE_POWER_PINS
  `define RING_BUSES \
      .VDDIO(vddio), .VDDIO_Q(vddio_q), .VDDA(vdda), .VCCD(vccd), .VSWITCH(vddio), \
      .VCCHIB(vccd), .VSSA(vssa), .VSSD(vssd), .VSSIO_Q(vssio_q), .VSSIO(vssio)
  `define RING_BUSES_C `RING_BUSES,
  `define SUPPLY_PAD(CELL, NAME, PIN, PORT) \
      (* keep *) CELL NAME (`RING_BUSES, .PIN(PORT));
`else
  `define RING_BUSES_C
  `define SUPPLY_PAD(CELL, NAME, PIN, PORT) \
      (* keep *) CELL NAME ();
`endif

// Pins that are tied the same way on every signal pad. NAME_hv1 / NAME_hv0 are 3.3 V nets
// that stay inside the pad ring; NAME_one / NAME_zero come from the pad's tie cell.
`define GPIO_COMMON(NAME) \
      `RING_BUSES_C \
      .TIE_HI_ESD(NAME``_hv1), .TIE_LO_ESD(NAME``_hv0), \
      .ENABLE_H(NAME``_hv1), .ENABLE_VDDA_H(NAME``_hv1), .HLD_H_N(NAME``_hv1), \
      .ENABLE_INP_H(NAME``_hv0), .ENABLE_VSWITCH_H(NAME``_hv0), \
      .ENABLE_VDDIO(NAME``_one), \
      .VTRIP_SEL(NAME``_zero), .IB_MODE_SEL(NAME``_zero), .SLOW(NAME``_zero), \
      .HLD_OVR(NAME``_zero), .ANALOG_EN(NAME``_zero), .ANALOG_SEL(NAME``_zero), \
      .ANALOG_POL(NAME``_zero), \
      .IN_H(), .PAD_A_NOESD_H(), .PAD_A_ESD_0_H(), .PAD_A_ESD_1_H(), \
      .AMUXBUS_A(), .AMUXBUS_B()

`define GPIO_TIES(NAME) \
    wire NAME``_hv1, NAME``_hv0, NAME``_one, NAME``_zero; \
    (* keep *) sky130_fd_sc_hd__conb_1 NAME``_tie (.HI(NAME``_one), .LO(NAME``_zero));

// chip pin -> core
`define INPUT_PAD(NAME, PIN, CORE) \
    `GPIO_TIES(NAME) \
    sky130_ef_io__gpiov2_pad_wrapped NAME ( \
      `GPIO_COMMON(NAME), \
      .PAD(PIN), .IN(CORE), .OUT(NAME``_zero), .OE_N(NAME``_one), .INP_DIS(NAME``_zero), \
      .DM({NAME``_zero, NAME``_zero, NAME``_one}));

// core -> chip pin
`define OUTPUT_PAD(NAME, PIN, CORE) \
    `GPIO_TIES(NAME) \
    sky130_ef_io__gpiov2_pad_wrapped NAME ( \
      `GPIO_COMMON(NAME), \
      .PAD(PIN), .IN(), .OUT(CORE), .OE_N(NAME``_zero), .INP_DIS(NAME``_one), \
      .DM({NAME``_one, NAME``_one, NAME``_zero}));

// bidirectional, output enable active low
`define BIDIR_PAD(NAME, PIN, CORE_IN, CORE_OUT, CORE_OE_N) \
    `GPIO_TIES(NAME) \
    sky130_ef_io__gpiov2_pad_wrapped NAME ( \
      `GPIO_COMMON(NAME), \
      .PAD(PIN), .IN(CORE_IN), .OUT(CORE_OUT), .OE_N(CORE_OE_N), .INP_DIS(NAME``_zero), \
      .DM({NAME``_one, NAME``_one, NAME``_zero}));

// The PAD pin of the pad cell is bidirectional, also on pads used as inputs.
// verilator lint_off ASSIGNIN
module eth_chip (
`ifdef USE_POWER_PINS
    // bond pads of the supply pads, one port each (_n, _e, _s, _w: side of the die)
    inout  wire       vccd_n,  vccd_e,  vccd_s,  vccd_w,     // core 1.8 V
    inout  wire       vssd_n,  vssd_e,  vssd_s,  vssd_w,
    inout  wire       vddio_n, vddio_e, vddio_s, vddio_w,    // I/O 3.3 V
    inout  wire       vssio_n, vssio_e, vssio_s, vssio_w,
    inout  wire       vdda_n,  vdda_e,                       // analog 3.3 V (pad analog switches)
    inout  wire       vssa_s,  vssa_w,
`endif
    input  wire       clk,          // host clock, 50 MHz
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
    inout  wire       mdio,

    input  wire       scan_en,
    input  wire       test_mode
);
`ifdef USE_POWER_PINS
    // ring buses: core 1.8 V, I/O 3.3 V, analog 3.3 V, quiet I/O supply (fed inside the
    // vddio / vssio pads)
    wire vccd, vssd, vddio, vssio, vdda, vssa, vddio_q, vssio_q;
`endif

    // core side of the pads
    wire       c_clk, c_rst_n;
    wire [7:0] c_tx_data;
    wire       c_tx_valid, c_tx_last, c_tx_ready;
    wire [7:0] c_rx_data;
    wire       c_rx_valid, c_rx_last, c_rx_err, c_rx_ready;
    wire [3:0] c_cfg_addr;
    wire [7:0] c_cfg_wdata;
    wire       c_cfg_we;
    wire [7:0] c_cfg_rdata;
    wire       c_mii_tx_clk;
    wire [3:0] c_mii_txd;
    wire       c_mii_tx_en, c_mii_tx_er;
    wire       c_mii_rx_clk;
    wire [3:0] c_mii_rxd;
    wire       c_mii_rx_dv, c_mii_rx_er;
    wire       c_mdc, c_mdio_i, c_mdio_o, c_mdio_oe;
    wire       c_scan_en, c_test_mode;
    wire       c_mdio_oe_n = ~c_mdio_oe;

    eth_mac_top u_core (
        .clk(c_clk), .rst_n(c_rst_n),
        .tx_data(c_tx_data), .tx_valid(c_tx_valid), .tx_last(c_tx_last), .tx_ready(c_tx_ready),
        .rx_data(c_rx_data), .rx_valid(c_rx_valid), .rx_last(c_rx_last), .rx_err(c_rx_err),
        .rx_ready(c_rx_ready),
        .cfg_addr(c_cfg_addr), .cfg_wdata(c_cfg_wdata), .cfg_we(c_cfg_we), .cfg_rdata(c_cfg_rdata),
        .mii_tx_clk(c_mii_tx_clk), .mii_txd(c_mii_txd), .mii_tx_en(c_mii_tx_en),
        .mii_tx_er(c_mii_tx_er),
        .mii_rx_clk(c_mii_rx_clk), .mii_rxd(c_mii_rxd), .mii_rx_dv(c_mii_rx_dv),
        .mii_rx_er(c_mii_rx_er),
        .mdc(c_mdc), .mdio_i(c_mdio_i), .mdio_o(c_mdio_o), .mdio_oe(c_mdio_oe),
        .scan_en(c_scan_en), .test_mode(c_test_mode)
    );

    // ---------------- west, south to north: transmit stream, register address ----------------
    `INPUT_PAD (pad_tx_data_0, tx_data[0], c_tx_data[0])
    `INPUT_PAD (pad_tx_data_1, tx_data[1], c_tx_data[1])
    `SUPPLY_PAD(sky130_ef_io__vssio_hvc_clamped_pad, pad_vssio_w, VSSIO_PAD, vssio_w)
    `INPUT_PAD (pad_tx_data_2, tx_data[2], c_tx_data[2])
    `INPUT_PAD (pad_tx_data_3, tx_data[3], c_tx_data[3])
    `INPUT_PAD (pad_tx_data_4, tx_data[4], c_tx_data[4])
    `SUPPLY_PAD(sky130_ef_io__vccd_lvc_clamped_pad, pad_vccd_w, VCCD_PAD, vccd_w)
    `INPUT_PAD (pad_tx_data_5, tx_data[5], c_tx_data[5])
    `INPUT_PAD (pad_tx_data_6, tx_data[6], c_tx_data[6])
    `INPUT_PAD (pad_tx_data_7, tx_data[7], c_tx_data[7])
    `SUPPLY_PAD(sky130_ef_io__vssd_lvc_clamped_pad, pad_vssd_w, VSSD_PAD, vssd_w)
    `INPUT_PAD (pad_tx_valid,  tx_valid,   c_tx_valid)
    `INPUT_PAD (pad_tx_last,   tx_last,    c_tx_last)
    `OUTPUT_PAD(pad_tx_ready,  tx_ready,   c_tx_ready)
    `SUPPLY_PAD(sky130_ef_io__vssa_hvc_clamped_pad, pad_vssa_w, VSSA_PAD, vssa_w)
    `INPUT_PAD (pad_cfg_we,     cfg_we,      c_cfg_we)
    `INPUT_PAD (pad_cfg_addr_0, cfg_addr[0], c_cfg_addr[0])
    `INPUT_PAD (pad_cfg_addr_1, cfg_addr[1], c_cfg_addr[1])
    `SUPPLY_PAD(sky130_ef_io__vddio_hvc_clamped_pad, pad_vddio_w, VDDIO_PAD, vddio_w)
    `INPUT_PAD (pad_cfg_addr_2, cfg_addr[2], c_cfg_addr[2])
    `INPUT_PAD (pad_cfg_addr_3, cfg_addr[3], c_cfg_addr[3])

    // ---------------- north, west to east: register data ----------------
    `INPUT_PAD (pad_cfg_wdata_0, cfg_wdata[0], c_cfg_wdata[0])
    `INPUT_PAD (pad_cfg_wdata_1, cfg_wdata[1], c_cfg_wdata[1])
    `SUPPLY_PAD(sky130_ef_io__vssio_hvc_clamped_pad, pad_vssio_n, VSSIO_PAD, vssio_n)
    `INPUT_PAD (pad_cfg_wdata_2, cfg_wdata[2], c_cfg_wdata[2])
    `INPUT_PAD (pad_cfg_wdata_3, cfg_wdata[3], c_cfg_wdata[3])
    `INPUT_PAD (pad_cfg_wdata_4, cfg_wdata[4], c_cfg_wdata[4])
    `SUPPLY_PAD(sky130_ef_io__vccd_lvc_clamped_pad, pad_vccd_n, VCCD_PAD, vccd_n)
    `INPUT_PAD (pad_cfg_wdata_5, cfg_wdata[5], c_cfg_wdata[5])
    `INPUT_PAD (pad_cfg_wdata_6, cfg_wdata[6], c_cfg_wdata[6])
    `INPUT_PAD (pad_cfg_wdata_7, cfg_wdata[7], c_cfg_wdata[7])
    `SUPPLY_PAD(sky130_ef_io__vdda_hvc_clamped_pad, pad_vdda_n, VDDA_PAD, vdda_n)
    `OUTPUT_PAD(pad_cfg_rdata_0, cfg_rdata[0], c_cfg_rdata[0])
    `OUTPUT_PAD(pad_cfg_rdata_1, cfg_rdata[1], c_cfg_rdata[1])
    `OUTPUT_PAD(pad_cfg_rdata_2, cfg_rdata[2], c_cfg_rdata[2])
    `SUPPLY_PAD(sky130_ef_io__vssd_lvc_clamped_pad, pad_vssd_n, VSSD_PAD, vssd_n)
    `OUTPUT_PAD(pad_cfg_rdata_3, cfg_rdata[3], c_cfg_rdata[3])
    `OUTPUT_PAD(pad_cfg_rdata_4, cfg_rdata[4], c_cfg_rdata[4])
    `OUTPUT_PAD(pad_cfg_rdata_5, cfg_rdata[5], c_cfg_rdata[5])
    `SUPPLY_PAD(sky130_ef_io__vddio_hvc_clamped_pad, pad_vddio_n, VDDIO_PAD, vddio_n)
    `OUTPUT_PAD(pad_cfg_rdata_6, cfg_rdata[6], c_cfg_rdata[6])
    `OUTPUT_PAD(pad_cfg_rdata_7, cfg_rdata[7], c_cfg_rdata[7])

    // ---------------- east, south to north: MII, MDIO ----------------
    `INPUT_PAD (pad_mii_rx_clk, mii_rx_clk, c_mii_rx_clk)
    `INPUT_PAD (pad_mii_rx_dv,  mii_rx_dv,  c_mii_rx_dv)
    `SUPPLY_PAD(sky130_ef_io__vssio_hvc_clamped_pad, pad_vssio_e, VSSIO_PAD, vssio_e)
    `INPUT_PAD (pad_mii_rxd_0,  mii_rxd[0], c_mii_rxd[0])
    `INPUT_PAD (pad_mii_rxd_1,  mii_rxd[1], c_mii_rxd[1])
    `INPUT_PAD (pad_mii_rxd_2,  mii_rxd[2], c_mii_rxd[2])
    `SUPPLY_PAD(sky130_ef_io__vccd_lvc_clamped_pad, pad_vccd_e, VCCD_PAD, vccd_e)
    `INPUT_PAD (pad_mii_rxd_3,  mii_rxd[3], c_mii_rxd[3])
    `INPUT_PAD (pad_mii_rx_er,  mii_rx_er,  c_mii_rx_er)
    `OUTPUT_PAD(pad_mdc,        mdc,        c_mdc)
    `SUPPLY_PAD(sky130_ef_io__vdda_hvc_clamped_pad, pad_vdda_e, VDDA_PAD, vdda_e)
    `BIDIR_PAD (pad_mdio,       mdio,       c_mdio_i, c_mdio_o, c_mdio_oe_n)
    `INPUT_PAD (pad_mii_tx_clk, mii_tx_clk, c_mii_tx_clk)
    `OUTPUT_PAD(pad_mii_tx_en,  mii_tx_en,  c_mii_tx_en)
    `SUPPLY_PAD(sky130_ef_io__vssd_lvc_clamped_pad, pad_vssd_e, VSSD_PAD, vssd_e)
    `OUTPUT_PAD(pad_mii_txd_0,  mii_txd[0], c_mii_txd[0])
    `OUTPUT_PAD(pad_mii_txd_1,  mii_txd[1], c_mii_txd[1])
    `OUTPUT_PAD(pad_mii_txd_2,  mii_txd[2], c_mii_txd[2])
    `SUPPLY_PAD(sky130_ef_io__vddio_hvc_clamped_pad, pad_vddio_e, VDDIO_PAD, vddio_e)
    `OUTPUT_PAD(pad_mii_txd_3,  mii_txd[3], c_mii_txd[3])
    `OUTPUT_PAD(pad_mii_tx_er,  mii_tx_er,  c_mii_tx_er)

    // ---------------- south, west to east: test, reset, clock, receive stream ----------------
    `INPUT_PAD (pad_scan_en,   scan_en,    c_scan_en)
    `INPUT_PAD (pad_test_mode, test_mode,  c_test_mode)
    `SUPPLY_PAD(sky130_ef_io__vssio_hvc_clamped_pad, pad_vssio_s, VSSIO_PAD, vssio_s)
    `INPUT_PAD (pad_rst_n,     rst_n,      c_rst_n)
    `INPUT_PAD (pad_clk,       clk,        c_clk)
    `INPUT_PAD (pad_rx_ready,  rx_ready,   c_rx_ready)
    `SUPPLY_PAD(sky130_ef_io__vccd_lvc_clamped_pad, pad_vccd_s, VCCD_PAD, vccd_s)
    `OUTPUT_PAD(pad_rx_valid,  rx_valid,   c_rx_valid)
    `OUTPUT_PAD(pad_rx_last,   rx_last,    c_rx_last)
    `OUTPUT_PAD(pad_rx_err,    rx_err,     c_rx_err)
    `SUPPLY_PAD(sky130_ef_io__vssa_hvc_clamped_pad, pad_vssa_s, VSSA_PAD, vssa_s)
    `OUTPUT_PAD(pad_rx_data_0, rx_data[0], c_rx_data[0])
    `OUTPUT_PAD(pad_rx_data_1, rx_data[1], c_rx_data[1])
    `OUTPUT_PAD(pad_rx_data_2, rx_data[2], c_rx_data[2])
    `SUPPLY_PAD(sky130_ef_io__vssd_lvc_clamped_pad, pad_vssd_s, VSSD_PAD, vssd_s)
    `OUTPUT_PAD(pad_rx_data_3, rx_data[3], c_rx_data[3])
    `OUTPUT_PAD(pad_rx_data_4, rx_data[4], c_rx_data[4])
    `OUTPUT_PAD(pad_rx_data_5, rx_data[5], c_rx_data[5])
    `SUPPLY_PAD(sky130_ef_io__vddio_hvc_clamped_pad, pad_vddio_s, VDDIO_PAD, vddio_s)
    `OUTPUT_PAD(pad_rx_data_6, rx_data[6], c_rx_data[6])
    `OUTPUT_PAD(pad_rx_data_7, rx_data[7], c_rx_data[7])
endmodule
// verilator lint_on ASSIGNIN

`undef RING_BUSES_C
`undef SUPPLY_PAD
`undef GPIO_COMMON
`undef GPIO_TIES
`undef INPUT_PAD
`undef OUTPUT_PAD
`undef BIDIR_PAD
`ifdef USE_POWER_PINS
  `undef RING_BUSES
`endif
`default_nettype wire
