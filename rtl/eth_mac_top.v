// 10/100/1000 Mbit/s Ethernet MAC with a combined MII/GMII interface.
//
//   host side (clk)                                                   PHY side
//   tx stream -> TX frame buffer (2 KB SRAM) -> small FIFO -> mac_tx -> TXD   (TX clock)
//   rx stream <- RX frame buffer (2 KB SRAM) <- small FIFO <- mac_rx <- RXD   (RX clock)
//   registers, statistics, interrupt, MDIO master
//
// Both frame buffers live in the host clock domain; the two small FIFOs carry 32-bit words
// across to the MAC clocks. A frame is transmitted only when it is complete in the buffer,
// and a received frame reaches the host only when it is complete and good.
//
// Clocks:
//   clk          host clock, 50 MHz (at least 40 MHz for gigabit)
//   gmii_tx_clk  MII TX_CLK from the PHY, 25 or 2.5 MHz, used at 10/100 Mbit/s
//   clk125       125 MHz reference, used at 1000 Mbit/s and sent back out as gmii_gtx_clk
//   gmii_rx_clk  RX_CLK from the PHY, 25 or 2.5 MHz (MII) or 125 MHz (GMII)
// Switch between MII and GMII (CTRL0[6]) only while TX and RX are disabled.
//
// Register map: see eth_regs.v.
`default_nettype none
module eth_mac_top (
    input  wire       clk,
    input  wire       rst_n,

    // transmit stream: one frame from the destination address to the last payload byte
    input  wire [7:0] tx_data,
    input  wire       tx_valid,
    input  wire       tx_last,
    output wire       tx_ready,

    // receive stream: same format, FCS removed, only good frames
    output wire [7:0] rx_data,     // [2:0] carry the scan outputs in test mode
    output wire       rx_valid,
    output wire       rx_last,
    input  wire       rx_ready,

    // registers
    input  wire [7:0] cfg_addr,
    input  wire [7:0] cfg_wdata,
    input  wire       cfg_we,
    output wire [7:0] cfg_rdata,
    output wire       irq,

    // MII / GMII
    input  wire       gmii_tx_clk,
    input  wire       clk125,
    output wire       gmii_gtx_clk,
    output wire [7:0] gmii_txd,    // MII uses [3:0]
    output wire       gmii_tx_en,
    output wire       gmii_tx_er,
    input  wire       gmii_rx_clk,
    input  wire [7:0] gmii_rxd,    // MII uses [3:0]
    input  wire       gmii_rx_dv,
    input  wire       gmii_rx_er,
    input  wire       gmii_col,
    input  wire       gmii_crs,

    // MDIO
    output wire       mdc,
    input  wire       mdio_i,
    output wire       mdio_o,
    output wire       mdio_oe,

    // production test: three scan chains, one per clock domain.
    // With test_mode high, cfg_wdata[2:0] are the scan inputs and rx_data[2:0] the scan outputs
    // (chain 0: clk, chain 1: TX clock, chain 2: RX clock), the TX clock is gmii_tx_clk and
    // the memories are bypassed.
    input  wire       scan_en,
    input  wire       test_mode
);
    // ---------------- registers ----------------
    wire [47:0]  mac_addr;
    wire [143:0] ex_addr;
    wire [2:0]   ex_en;
    wire [63:0]  hash;
    wire [6:0]   ctrl0;
    wire [1:0]   ctrl1;
    wire [7:0]   wm_hi, wm_lo;
    wire [4:0]   md_phy, md_reg;
    wire [15:0]  md_wdata, md_rdata;
    wire         md_start_rd, md_start_wr, md_busy;
    wire [9:0]   rx_level, tx_level;
    wire [10:0]  ev;

    wire c_tx_en   = ctrl0[0];
    wire c_rx_en   = ctrl0[1];
    wire c_promisc = ctrl0[2];
    wire c_multi   = ctrl0[3];
    wire c_hash    = ctrl0[4];
    wire c_half    = ctrl0[5];
    wire c_gmii    = ctrl0[6];
    wire c_fc_rx   = ctrl1[0];
    wire c_fc_tx   = ctrl1[1];

    // ---------------- clocks and resets ----------------
    wire tx_clk;
    clk_mux2 u_txclk_mux (.a(gmii_tx_clk), .b(clk125), .sel(c_gmii & ~test_mode), .x(tx_clk));
    assign gmii_gtx_clk = tx_clk;

    // receive pins: sampled next to the pads, see rx_io in eth_util.v
    wire       rx_clk, io_dv, io_er;
    wire [7:0] io_rxd;
    rx_io u_rx_io (
        .pin_clk(gmii_rx_clk), .arst_n(rst_n),
        .rxd(gmii_rxd), .rx_dv(gmii_rx_dv), .rx_er(gmii_rx_er),
        .clk(rx_clk), .q_rxd(io_rxd), .q_dv(io_dv), .q_er(io_er)
    );

    wire rst_s_n, rst_tx_n, rst_rx_n;   // the MAC blocks
    wire rst_sb_n, rst_txf_n, rst_rxf_n;  // FIFO sides and synchronizers of the same domains
    reset_sync u_rs_sys (.clk(clk),         .arst_n(rst_n), .test_mode(test_mode), .rst_n(rst_s_n), .rst_b_n(rst_sb_n));
    reset_sync u_rs_tx  (.clk(tx_clk),      .arst_n(rst_n), .test_mode(test_mode), .rst_n(rst_tx_n), .rst_b_n(rst_txf_n));
    reset_sync u_rs_rx  (.clk(rx_clk), .arst_n(rst_n), .test_mode(test_mode), .rst_n(rst_rx_n), .rst_b_n(rst_rxf_n));

    // ---------------- scan hooks (see scan_hook in eth_util.v) ----------------
    wire       scan_se;
    wire [2:0] scan_si, scan_so;
    wire [2:0] scan_ck_unused;
    scan_hook u_scan_se   (.a(scan_en),      .x(scan_se));
    scan_hook u_scan_ck_0 (.a(clk),          .x(scan_ck_unused[0]));
    scan_hook u_scan_ck_1 (.a(tx_clk),       .x(scan_ck_unused[1]));
    scan_hook u_scan_ck_2 (.a(rx_clk),  .x(scan_ck_unused[2]));
    scan_hook u_scan_si_0 (.a(cfg_wdata[0]), .x(scan_si[0]));
    scan_hook u_scan_si_1 (.a(cfg_wdata[1]), .x(scan_si[1]));
    scan_hook u_scan_si_2 (.a(cfg_wdata[2]), .x(scan_si[2]));
    scan_hook u_scan_so_0 (.a(1'b0),         .x(scan_so[0]));
    scan_hook u_scan_so_1 (.a(1'b0),         .x(scan_so[1]));
    scan_hook u_scan_so_2 (.a(1'b0),         .x(scan_so[2]));

    eth_regs u_regs (
        .clk(clk), .rst_n(rst_s_n),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata), .cfg_we(cfg_we), .cfg_rdata(cfg_rdata), .irq(irq),
        .mac_addr(mac_addr), .ex_addr(ex_addr), .ex_en(ex_en), .hash(hash),
        .ctrl0(ctrl0), .ctrl1(ctrl1), .wm_hi(wm_hi), .wm_lo(wm_lo),
        .md_phy(md_phy), .md_reg(md_reg), .md_wdata(md_wdata),
        .md_start_rd(md_start_rd), .md_start_wr(md_start_wr), .md_rdata(md_rdata), .md_busy(md_busy),
        .rx_level(rx_level), .tx_level(tx_level), .ev(ev)
    );

    mdio_master u_mdio (
        .clk(clk), .rst_n(rst_s_n),
        .start_rd(md_start_rd), .start_wr(md_start_wr),
        .phy_addr(md_phy), .reg_addr(md_reg), .wdata(md_wdata), .rdata(md_rdata), .busy(md_busy),
        .mdc(mdc), .mdio_i(mdio_i), .mdio_o(mdio_o), .mdio_oe(mdio_oe)
    );

    // ---------------- memories ----------------
    // Port 0 writes, port 1 reads, both on the host clock. In test mode the read data is
    // replaced by scan flip-flops (below).
    wire        t_s0_en, t_s1_en, r_s0_en, r_s1_en;
    wire [8:0]  t_s0_addr, t_s1_addr, r_s0_addr, r_s1_addr;
    wire [31:0] t_s0_din, r_s0_din, t_mem_q, r_mem_q;
    wire [31:0] t_s1_dout, r_s1_dout;            // behind the output stage

    // Scan test of the logic around the memories. The memories themselves are not part of
    // the scan test, so in test mode their data outputs are replaced by four scan flip-flops
    // each (byp), and what goes into them is folded into flip-flops by exclusive-or: the read
    // side into byp, the write side into obs, which has no other purpose. The write pins are
    // on one edge of a macro and the read pins on the opposite one, hence two registers.
    // Outside test mode all of them stay at zero.
    wire [3:0] t_fold_w = t_s0_din[3:0] ^ t_s0_din[7:4] ^ t_s0_din[11:8] ^ t_s0_din[15:12] ^ t_s0_din[19:16]
                        ^ t_s0_din[23:20] ^ t_s0_din[27:24] ^ t_s0_din[31:28]
                        ^ t_s0_addr[3:0] ^ t_s0_addr[7:4] ^ {3'b000, t_s0_addr[8]} ^ {2'b00, t_s0_en, 1'b0};
    wire [3:0] r_fold_w = r_s0_din[3:0] ^ r_s0_din[7:4] ^ r_s0_din[11:8] ^ r_s0_din[15:12] ^ r_s0_din[19:16]
                        ^ r_s0_din[23:20] ^ r_s0_din[27:24] ^ r_s0_din[31:28]
                        ^ r_s0_addr[3:0] ^ r_s0_addr[7:4] ^ {3'b000, r_s0_addr[8]} ^ {2'b00, r_s0_en, 1'b0};
    wire [3:0] t_fold_r = t_s1_addr[3:0] ^ t_s1_addr[7:4] ^ {3'b000, t_s1_addr[8]} ^ {2'b00, t_s1_en, 1'b0};
    wire [3:0] r_fold_r = r_s1_addr[3:0] ^ r_s1_addr[7:4] ^ {3'b000, r_s1_addr[8]} ^ {2'b00, r_s1_en, 1'b0};
    reg  [3:0] t_byp, r_byp;
    (* keep *) reg [3:0] t_obs, r_obs;
    always @(posedge clk or negedge rst_sb_n)
        if (!rst_sb_n) begin
            t_byp <= 4'd0; r_byp <= 4'd0; t_obs <= 4'd0; r_obs <= 4'd0;
        end else if (test_mode) begin
            t_byp <= t_fold_r; r_byp <= r_fold_r; t_obs <= t_fold_w; r_obs <= r_fold_w;
        end
    wire [31:0] t_q0_unused, r_q0_unused;

    sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_tx (
        .clk0(clk), .csb0(~t_s0_en), .web0(1'b0), .wmask0(4'hF), .addr0(t_s0_addr),
        .din0(t_s0_din), .dout0(t_q0_unused),
        .clk1(clk), .csb1(~t_s1_en), .addr1(t_s1_addr), .dout1(t_mem_q)
    );
    sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_rx (
        .clk0(clk), .csb0(~r_s0_en), .web0(1'b0), .wmask0(4'hF), .addr0(r_s0_addr),
        .din0(r_s0_din), .dout0(r_q0_unused),
        .clk1(clk), .csb1(~r_s1_en), .addr1(r_s1_addr), .dout1(r_mem_q)
    );

    sram_obuf u_tq_buf (.a(t_mem_q), .byp(t_byp), .sel(test_mode), .x(t_s1_dout));
    sram_obuf u_rq_buf (.a(r_mem_q), .byp(r_byp), .sel(test_mode), .x(r_s1_dout));

    // ---------------- transmit ----------------
    wire [34:0] tf_wdata, tf_rdata;
    wire        tf_we, tf_full, tf_re, tf_empty;
    wire [2:0]  vd_wdata, vd_rdata;
    wire        vd_we, vd_full, vd_re, vd_empty;
    wire [15:0] pq_wdata, pq_rdata;
    wire        pq_we, pq_full_unused, pq_re, pq_empty;
    wire        xoff, xoff_tx, tx_en_tx, col_tx, crs_tx;

    tx_path u_txp (
        .clk(clk), .rst_n(rst_s_n),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_last(tx_last), .tx_ready(tx_ready),
        .half(c_half),
        .tf_wdata(tf_wdata), .tf_we(tf_we), .tf_full(tf_full),
        .vd_rdata(vd_rdata), .vd_empty(vd_empty), .vd_re(vd_re),
        .s0_en(t_s0_en), .s0_addr(t_s0_addr), .s0_din(t_s0_din),
        .s1_en(t_s1_en), .s1_addr(t_s1_addr), .s1_dout(t_s1_dout),
        .level(tx_level),
        .ev_ok(ev[0]), .ev_drop(ev[1]), .ev_col(ev[2]), .ev_pause(ev[3])
    );

    async_fifo #(.W(35), .AW(3)) u_tx_fifo (
        .wclk(clk),    .wrst_n(rst_sb_n),  .winc(tf_we), .wdata(tf_wdata), .wfull(tf_full),
        .rclk(tx_clk), .rrst_n(rst_txf_n), .rinc(tf_re), .rdata(tf_rdata), .rempty(tf_empty)
    );
    async_fifo #(.W(3), .AW(2)) u_vd_fifo (
        .wclk(tx_clk), .wrst_n(rst_txf_n), .winc(vd_we), .wdata(vd_wdata), .wfull(vd_full),
        .rclk(clk),    .rrst_n(rst_sb_n),  .rinc(vd_re), .rdata(vd_rdata), .rempty(vd_empty)
    );

    sync2 u_s_txen (.clk(tx_clk), .rst_n(rst_tx_n), .d(c_tx_en),  .q(tx_en_tx));
    sync2 u_s_xoff (.clk(tx_clk), .rst_n(rst_tx_n), .d(xoff),     .q(xoff_tx));
    sync2 u_s_col  (.clk(tx_clk), .rst_n(rst_tx_n), .d(gmii_col), .q(col_tx));
    sync2 u_s_crs  (.clk(tx_clk), .rst_n(rst_tx_n), .d(gmii_crs), .q(crs_tx));

    mac_tx u_tx (
        .clk(tx_clk), .rst_n(rst_tx_n),
        .enable(tx_en_tx), .gmii(c_gmii), .half(c_half), .fc_tx_en(c_fc_tx), .mac_addr(mac_addr),
        .fifo_rdata(tf_rdata), .fifo_empty(tf_empty), .fifo_re(tf_re),
        .pq_rdata(pq_rdata), .pq_empty(pq_empty), .pq_re(pq_re), .xoff(xoff_tx),
        .vd_wdata(vd_wdata), .vd_we(vd_we), .vd_full(vd_full),
        .col(col_tx), .crs(crs_tx),
        .txd(gmii_txd), .tx_en(gmii_tx_en), .tx_er(gmii_tx_er)
    );

    // ---------------- receive ----------------
    wire [32:0] rf_wdata, rf_rdata;
    wire        rf_we, rf_full, rf_re, rf_empty;
    wire        rx_en_rx;
    wire [7:0]  rx_data_i;

    sync2 u_s_rxen (.clk(rx_clk), .rst_n(rst_rx_n), .d(c_rx_en), .q(rx_en_rx));

    mac_rx u_rx (
        .clk(rx_clk), .rst_n(rst_rx_n),
        .enable(rx_en_rx), .gmii(c_gmii), .promisc(c_promisc), .multi_all(c_multi),
        .hash_en(c_hash), .fc_rx_en(c_fc_rx & ~c_half),
        .mac_addr(mac_addr), .ex_addr(ex_addr), .ex_en(ex_en), .hash(hash),
        .rxd(io_rxd), .rx_dv(io_dv), .rx_er(io_er),
        .fifo_wdata(rf_wdata), .fifo_we(rf_we), .fifo_full(rf_full),
        .pq_wdata(pq_wdata), .pq_we(pq_we)
    );

    async_fifo #(.W(33), .AW(3)) u_rx_fifo (
        .wclk(rx_clk), .wrst_n(rst_rxf_n), .winc(rf_we), .wdata(rf_wdata), .wfull(rf_full),
        .rclk(clk),         .rrst_n(rst_sb_n),  .rinc(rf_re), .rdata(rf_rdata), .rempty(rf_empty)
    );
    // received pause times go straight from the RX clock to the TX clock
    async_fifo #(.W(16), .AW(2)) u_pq_fifo (
        .wclk(rx_clk), .wrst_n(rst_rxf_n), .winc(pq_we), .wdata(pq_wdata), .wfull(pq_full_unused),
        .rclk(tx_clk),      .rrst_n(rst_txf_n), .rinc(pq_re), .rdata(pq_rdata), .rempty(pq_empty)
    );

    rx_path u_rxp (
        .clk(clk), .rst_n(rst_s_n),
        .rf_rdata(rf_rdata), .rf_empty(rf_empty), .rf_re(rf_re),
        .rx_data(rx_data_i), .rx_valid(rx_valid), .rx_last(rx_last), .rx_ready(rx_ready),
        .fc_tx_en(c_fc_tx & ~c_half), .wm_hi(wm_hi), .wm_lo(wm_lo), .xoff(xoff),
        .s0_en(r_s0_en), .s0_addr(r_s0_addr), .s0_din(r_s0_din),
        .s1_en(r_s1_en), .s1_addr(r_s1_addr), .s1_dout(r_s1_dout),
        .level(rx_level),
        .ev_ok(ev[4]), .ev_crc(ev[5]), .ev_len(ev[6]), .ev_sym(ev[7]), .ev_drop(ev[8]),
        .ev_pause(ev[9]), .ev_align(ev[10])
    );

    assign rx_data = {rx_data_i[7:3], test_mode ? scan_so : rx_data_i[2:0]};

    wire unused = &{1'b0, scan_se, scan_si, scan_ck_unused, t_q0_unused, r_q0_unused, pq_full_unused, 1'b0};
endmodule
`default_nettype wire
