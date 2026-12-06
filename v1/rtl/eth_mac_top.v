// 10/100 Mbit/s Ethernet MAC with MII, full duplex.
//
//   host side (clk)                              PHY side
//   tx_data/valid/last/ready -> TX FIFO -> mac_tx -> MII TX (mii_tx_clk)
//   rx_data/valid/last/err   <- RX FIFO <- mac_rx <- MII RX (mii_rx_clk)
//   cfg_* register port, MDIO master
//
// Register map (cfg_addr):
//   0..5  station MAC address, byte 0 is the first byte on the wire
//   6     control: [0] promiscuous, [1] accept multicast, [2] TX enable, [3] RX enable
//   7     MDIO PHY address [4:0]
//   8     MDIO register address [4:0]
//   9,10  MDIO write data low, high
//   11    MDIO command: write [0] start read, [1] start write; read [0] busy
//   12,13 MDIO read data low, high
//   14    good frames received (wraps)
//   15    bad frames received (wraps)
`default_nettype none
module eth_mac_top (
    input  wire       clk,
    input  wire       rst_n,

    // transmit stream
    input  wire [7:0] tx_data,
    input  wire       tx_valid,
    input  wire       tx_last,
    output wire       tx_ready,

    // receive stream
    output wire [7:0] rx_data,     // [2:0] carry the scan outputs in test mode
    output wire       rx_valid,
    output wire       rx_last,
    output wire       rx_err,
    input  wire       rx_ready,

    // registers
    input  wire [3:0] cfg_addr,
    input  wire [7:0] cfg_wdata,
    input  wire       cfg_we,
    output reg  [7:0] cfg_rdata,

    // MII
    input  wire       mii_tx_clk,
    output wire [3:0] mii_txd,
    output wire       mii_tx_en,
    output wire       mii_tx_er,
    input  wire       mii_rx_clk,
    input  wire [3:0] mii_rxd,
    input  wire       mii_rx_dv,
    input  wire       mii_rx_er,

    // MDIO
    output wire       mdc,
    input  wire       mdio_i,
    output wire       mdio_o,
    output wire       mdio_oe,

    // production test: three scan chains, one per clock domain.
    // With test_mode high, cfg_wdata[2:0] are the scan inputs and rx_data[2:0] the scan outputs
    // (chain 0: clk, chain 1: mii_tx_clk, chain 2: mii_rx_clk).
    input  wire       scan_en,
    input  wire       test_mode
);
    // ---------------- resets ----------------
    wire rst_s_n, rst_tx_n, rst_rx_n;
    reset_sync u_rs_sys (.clk(clk),        .arst_n(rst_n), .test_mode(test_mode), .rst_n(rst_s_n));
    reset_sync u_rs_tx  (.clk(mii_tx_clk), .arst_n(rst_n), .test_mode(test_mode), .rst_n(rst_tx_n));
    reset_sync u_rs_rx  (.clk(mii_rx_clk), .arst_n(rst_n), .test_mode(test_mode), .rst_n(rst_rx_n));

    // ---------------- scan hooks (see scan_hook in eth_util.v) ----------------
    wire       scan_se;
    wire [2:0] scan_si, scan_so;
    wire [2:0] scan_ck_unused;
    scan_hook u_scan_se   (.a(scan_en),      .x(scan_se));
    scan_hook u_scan_ck_0 (.a(clk),          .x(scan_ck_unused[0]));
    scan_hook u_scan_ck_1 (.a(mii_tx_clk),   .x(scan_ck_unused[1]));
    scan_hook u_scan_ck_2 (.a(mii_rx_clk),   .x(scan_ck_unused[2]));
    scan_hook u_scan_si_0 (.a(cfg_wdata[0]), .x(scan_si[0]));
    scan_hook u_scan_si_1 (.a(cfg_wdata[1]), .x(scan_si[1]));
    scan_hook u_scan_si_2 (.a(cfg_wdata[2]), .x(scan_si[2]));
    scan_hook u_scan_so_0 (.a(1'b0),         .x(scan_so[0]));
    scan_hook u_scan_so_1 (.a(1'b0),         .x(scan_so[1]));
    scan_hook u_scan_so_2 (.a(1'b0),         .x(scan_so[2]));

    // ---------------- registers ----------------
    reg [47:0] mac_addr;
    reg [3:0]  ctrl;
    reg [4:0]  md_phy, md_reg;
    reg [15:0] md_wdata;
    reg        md_start_rd, md_start_wr;
    wire [15:0] md_rdata;
    wire        md_busy;
    reg [7:0]  cnt_ok, cnt_err;
    wire       ok_pulse, err_pulse;

    always @(posedge clk or negedge rst_s_n)
        if (!rst_s_n) begin
            mac_addr <= 48'h02_00_00_00_00_01; ctrl <= 4'b0000;
            md_phy <= 5'd0; md_reg <= 5'd0; md_wdata <= 16'd0;
            md_start_rd <= 1'b0; md_start_wr <= 1'b0;
            cnt_ok <= 8'd0; cnt_err <= 8'd0; cfg_rdata <= 8'd0;
        end else begin
            md_start_rd <= 1'b0; md_start_wr <= 1'b0;
            if (cfg_we) case (cfg_addr)
                4'd0:  mac_addr[47:40] <= cfg_wdata;
                4'd1:  mac_addr[39:32] <= cfg_wdata;
                4'd2:  mac_addr[31:24] <= cfg_wdata;
                4'd3:  mac_addr[23:16] <= cfg_wdata;
                4'd4:  mac_addr[15:8]  <= cfg_wdata;
                4'd5:  mac_addr[7:0]   <= cfg_wdata;
                4'd6:  ctrl            <= cfg_wdata[3:0];
                4'd7:  md_phy          <= cfg_wdata[4:0];
                4'd8:  md_reg          <= cfg_wdata[4:0];
                4'd9:  md_wdata[7:0]   <= cfg_wdata;
                4'd10: md_wdata[15:8]  <= cfg_wdata;
                4'd11: begin md_start_rd <= cfg_wdata[0]; md_start_wr <= cfg_wdata[1] & ~cfg_wdata[0]; end
                default: ;
            endcase
            if (ok_pulse)  cnt_ok  <= cnt_ok  + 8'd1;
            if (err_pulse) cnt_err <= cnt_err + 8'd1;
            case (cfg_addr)
                4'd0:  cfg_rdata <= mac_addr[47:40];
                4'd1:  cfg_rdata <= mac_addr[39:32];
                4'd2:  cfg_rdata <= mac_addr[31:24];
                4'd3:  cfg_rdata <= mac_addr[23:16];
                4'd4:  cfg_rdata <= mac_addr[15:8];
                4'd5:  cfg_rdata <= mac_addr[7:0];
                4'd6:  cfg_rdata <= {4'h0, ctrl};
                4'd7:  cfg_rdata <= {3'h0, md_phy};
                4'd8:  cfg_rdata <= {3'h0, md_reg};
                4'd9:  cfg_rdata <= md_wdata[7:0];
                4'd10: cfg_rdata <= md_wdata[15:8];
                4'd11: cfg_rdata <= {7'h0, md_busy};
                4'd12: cfg_rdata <= md_rdata[7:0];
                4'd13: cfg_rdata <= md_rdata[15:8];
                4'd14: cfg_rdata <= cnt_ok;
                default: cfg_rdata <= cnt_err;
            endcase
        end

    mdio_master u_mdio (
        .clk(clk), .rst_n(rst_s_n),
        .start_rd(md_start_rd), .start_wr(md_start_wr),
        .phy_addr(md_phy), .reg_addr(md_reg), .wdata(md_wdata),
        .rdata(md_rdata), .busy(md_busy),
        .mdc(mdc), .mdio_i(mdio_i), .mdio_o(mdio_o), .mdio_oe(mdio_oe)
    );

    // ---------------- transmit path ----------------
    wire       txf_full, txf_empty, txf_re, tx_en_s;
    wire [8:0] txf_rdata;

    assign tx_ready = ~txf_full;

    async_fifo #(.W(9), .AW(4)) u_txfifo (
        .wclk(clk), .wrst_n(rst_s_n), .winc(tx_valid), .wdata({tx_last, tx_data}), .wfull(txf_full),
        .rclk(mii_tx_clk), .rrst_n(rst_tx_n), .rinc(txf_re), .rdata(txf_rdata), .rempty(txf_empty)
    );

    sync2 u_s_txen (.clk(mii_tx_clk), .rst_n(rst_tx_n), .d(ctrl[2]), .q(tx_en_s));

    wire tx_done_tgl;
    mac_tx u_tx (
        .clk(mii_tx_clk), .rst_n(rst_tx_n), .enable(tx_en_s),
        .fifo_rdata(txf_rdata), .fifo_empty(txf_empty), .fifo_re(txf_re),
        .mii_txd(mii_txd), .mii_tx_en(mii_tx_en), .mii_tx_er(mii_tx_er),
        .done_tgl(tx_done_tgl)
    );

    // ---------------- receive path ----------------
    wire       rxf_full, rxf_empty, rxf_we, rx_en_s, promisc_s, multi_s;
    wire [9:0] rxf_wdata, rxf_rdata;
    wire       ok_tgl, err_tgl;

    sync2 u_s_rxen  (.clk(mii_rx_clk), .rst_n(rst_rx_n), .d(ctrl[3]), .q(rx_en_s));
    sync2 u_s_prom  (.clk(mii_rx_clk), .rst_n(rst_rx_n), .d(ctrl[0]), .q(promisc_s));
    sync2 u_s_multi (.clk(mii_rx_clk), .rst_n(rst_rx_n), .d(ctrl[1]), .q(multi_s));

    // mac_addr is quasi-static: written while RX is disabled.
    mac_rx u_rx (
        .clk(mii_rx_clk), .rst_n(rst_rx_n),
        .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv), .mii_rx_er(mii_rx_er),
        .enable(rx_en_s), .promisc(promisc_s), .multi(multi_s), .mac_addr(mac_addr),
        .fifo_we(rxf_we), .fifo_wdata(rxf_wdata), .fifo_full(rxf_full),
        .ok_tgl(ok_tgl), .err_tgl(err_tgl)
    );

    async_fifo #(.W(10), .AW(4)) u_rxfifo (
        .wclk(mii_rx_clk), .wrst_n(rst_rx_n), .winc(rxf_we), .wdata(rxf_wdata), .wfull(rxf_full),
        .rclk(clk), .rrst_n(rst_s_n), .rinc(rx_ready), .rdata(rxf_rdata), .rempty(rxf_empty)
    );

    assign rx_valid = ~rxf_empty;
    assign rx_data  = {rxf_rdata[7:3], test_mode ? scan_so : rxf_rdata[2:0]};
    assign rx_last  = rxf_rdata[8] & ~rxf_empty;
    assign rx_err   = rxf_rdata[9] & ~rxf_empty;

    toggle_sync u_t_ok  (.clk(clk), .rst_n(rst_s_n), .tgl(ok_tgl),  .pulse(ok_pulse));
    toggle_sync u_t_err (.clk(clk), .rst_n(rst_s_n), .tgl(err_tgl), .pulse(err_pulse));

    wire _unused = &{1'b0, tx_done_tgl, scan_se, scan_si, scan_ck_unused};
endmodule
`default_nettype wire
