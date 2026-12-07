// Self-checking test bench for eth_mac_top: a host model on one side, a PHY model (MII and
// GMII) and an MDIO slave on the other. Every frame is checked byte by byte against what was
// sent; the statistics registers are compared with the test bench's own counts at the end.
// The CRC function is anchored to the published check value of CRC-32 (0xCBF43926).
//
// Prints "RESULT: PASS" or "RESULT: FAIL". Runs on RTL and on the gate-level netlist.
`timescale 1ns/1ps
module tb_eth_mac;
    // ------------------------------------------------------------------ clocks
    reg clk = 0, tclk = 0, rclk = 0, c125 = 0, rst_n = 0;
    real rhalf = 20.01;                    // RX_CLK half period: 25 MHz (MII) or 125 MHz (GMII)
    always #10 clk  = ~clk;
    always #20 tclk = ~tclk;
    always #4  c125 = ~c125;
    initial begin #7; forever #(rhalf) rclk = ~rclk; end

    // ------------------------------------------------------------------ DUT
    reg  [7:0] tx_data = 0; reg tx_valid = 0, tx_last = 0; wire tx_ready;
    wire [7:0] rx_data; wire rx_valid, rx_last; reg rx_ready = 0;
    reg  [7:0] cfg_addr = 0, cfg_wdata = 0; reg cfg_we = 0; wire [7:0] cfg_rdata; wire irq;
    wire gtx_clk; wire [7:0] txd; wire tx_en, tx_er;
    reg  [7:0] rxd = 0; reg rx_dv = 0, rx_er = 0, col = 0, crs_force = 0;
    reg  half_mode = 0, gmii_mode = 0;
    wire crs = crs_force | (half_mode & tx_en);
    wire mdc, mdio_o, mdio_oe; reg phy_drive = 0, phy_bit = 1;
    wire mdio_line = mdio_oe ? mdio_o : (phy_drive ? phy_bit : 1'b1);   // pulled up

    eth_mac_top dut (
        .clk(clk), .rst_n(rst_n),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_last(tx_last), .tx_ready(tx_ready),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_last(rx_last), .rx_ready(rx_ready),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata), .cfg_we(cfg_we), .cfg_rdata(cfg_rdata), .irq(irq),
        .gmii_tx_clk(tclk), .clk125(c125), .gmii_gtx_clk(gtx_clk),
        .gmii_txd(txd), .gmii_tx_en(tx_en), .gmii_tx_er(tx_er),
        .gmii_rx_clk(rclk), .gmii_rxd(rxd), .gmii_rx_dv(rx_dv), .gmii_rx_er(rx_er),
        .gmii_col(col), .gmii_crs(crs),
        .mdc(mdc), .mdio_i(mdio_line), .mdio_o(mdio_o), .mdio_oe(mdio_oe),
        .scan_en(1'b0), .test_mode(1'b0)
    );

    // ------------------------------------------------------------------ helpers
    integer errors = 0;
    task fail(input [8*60-1:0] msg);
        begin
            errors = errors + 1;
            if (errors <= 12) $display("ERROR at %0t: %0s", $time, msg);
        end
    endtask

    function [31:0] crc_byte(input [31:0] c, input [7:0] d);
        integer i; reg [31:0] r;
        begin
            r = c;
            for (i = 0; i < 8; i = i + 1) r = (r >> 1) ^ ((r[0] ^ d[i]) ? 32'hEDB88320 : 32'h0);
            crc_byte = r;
        end
    endfunction

    function [7:0] pbyte(input integer seed, input integer i);
        reg [31:0] h;
        begin
            h = (seed * 32'h9E3779B1) ^ (i * 32'h85EBCA6B + 32'h01234567);
            h = h ^ (h >> 13); h = h * 32'hC2B2AE35; h = h ^ (h >> 16);
            pbyte = h[7:0];
        end
    endfunction

    localparam [47:0] MAC0 = 48'h02_AA_BB_CC_DD_01, MAC2 = 48'h02_AA_BB_CC_DD_22,
                      BCAST = 48'hFF_FF_FF_FF_FF_FF, MCAST = 48'h01_00_5E_00_00_FB,
                      OTHER = 48'h02_99_99_99_99_99, PAUSE_DA = 48'h01_80_C2_00_00_01,
                      PHY_SA = 48'h02_11_22_33_44_55;

    // ------------------------------------------------------------------ registers
    task reg_wr(input [7:0] a, input [7:0] d);
        begin
            @(negedge clk); cfg_addr = a; cfg_wdata = d; cfg_we = 1;
            @(negedge clk); cfg_we = 0;
        end
    endtask
    task reg_rd(input [7:0] a, output [7:0] d);
        begin
            @(negedge clk); cfg_addr = a;
            @(negedge clk); d = cfg_rdata;
        end
    endtask
    task reg_rd16(input [7:0] a, output [15:0] d);
        begin
            @(negedge clk); cfg_addr = a;
            @(negedge clk); d[7:0] = cfg_rdata; cfg_addr = a + 8'd1;
            @(negedge clk); d[15:8] = cfg_rdata;
        end
    endtask
    task set_mac(input [7:0] base, input [47:0] m);
        integer i;
        begin
            for (i = 0; i < 6; i = i + 1) reg_wr(base + i, m[8*(5-i) +: 8]);
        end
    endtask

    // ------------------------------------------------------------------ host receive side
    // expected frames: destination, length without FCS, seed, EtherType
    reg [47:0] eq_da [0:255]; integer eq_len [0:255]; integer eq_seed [0:255]; reg [15:0] eq_type [0:255];
    integer eq_head = 0, eq_tail = 0, rpos = 0, rx_seen = 0;
    integer rdy_mode = 1;                  // 0 stall, 1 always ready, 2 random
    reg [31:0] lfsr = 32'hC0FFEE11;
    always @(negedge clk) begin
        lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        rx_ready = (rdy_mode == 1) || (rdy_mode == 2 && lfsr[3:0] < 4'd11);
    end

    function [7:0] rxbyte(input [47:0] da, input [15:0] et, input integer seed, input integer i);
        begin
            if (i < 6)        rxbyte = da[8*(5-i) +: 8];
            else if (i < 12)  rxbyte = PHY_SA[8*(11-i) +: 8];
            else if (i == 12) rxbyte = et[15:8];
            else if (i == 13) rxbyte = et[7:0];
            else              rxbyte = pbyte(seed, i);
        end
    endfunction

    reg [7:0] exp_b;
    always @(posedge clk) if (rx_valid && rx_ready) begin
        if (eq_head == eq_tail) begin
            if (rpos == 0) fail("host received a frame that was not expected");
        end else begin
            exp_b = rxbyte(eq_da[eq_head % 256], eq_type[eq_head % 256], eq_seed[eq_head % 256], rpos);
            if (rx_data !== exp_b) begin
                fail("host receive data mismatch");
                if (errors <= 12) $display("   frame %0d byte %0d: got %h, expected %h", rx_seen, rpos, rx_data, exp_b);
            end
            if (rx_last && rpos + 1 != eq_len[eq_head % 256]) begin
                fail("host receive length mismatch");
                if (errors <= 30) $display("   frame %0d: got %0d bytes, expected %0d", rx_seen, rpos + 1, eq_len[eq_head % 256]);
            end
            if (!rx_last && rpos + 1 == eq_len[eq_head % 256]) fail("host receive: rx_last missing");
        end
        if (rx_last) begin
            rpos = 0; rx_seen = rx_seen + 1;
            if (eq_head != eq_tail) eq_head = eq_head + 1;
        end else rpos = rpos + 1;
    end

    // ------------------------------------------------------------------ PHY receive driver
    localparam F_BADCRC = 1, F_RXER = 2, F_DRIBBLE = 4, F_SHORTPRE = 8;
    reg [7:0] fb [0:2047];
    integer ifg_bytes = 12;

    task phy_byte(input [7:0] b, input er);
        begin
            if (gmii_mode) begin
                @(negedge rclk); rxd = b; rx_dv = 1; rx_er = er;
            end else begin
                @(negedge rclk); rxd = {4'h0, b[3:0]}; rx_dv = 1; rx_er = er;
                @(negedge rclk); rxd = {4'h0, b[7:4]};
            end
        end
    endtask

    // one frame on the receive pins: total length n with FCS, payload from seed
    task phy_frame(input [47:0] da, input [15:0] et, input integer n, input integer seed,
                   input integer flags, input expect);
        integer i; reg [31:0] c;
        begin
            c = 32'hFFFFFFFF;
            for (i = 0; i < n - 4; i = i + 1) begin
                fb[i] = rxbyte(da, et, seed, i);
                c = crc_byte(c, fb[i]);
            end
            c = ~c;
            if (flags & F_BADCRC) c = c ^ 32'h00010000;
            fb[n-4] = c[7:0]; fb[n-3] = c[15:8]; fb[n-2] = c[23:16]; fb[n-1] = c[31:24];
            if (expect) begin
                eq_da[eq_tail % 256] = da; eq_type[eq_tail % 256] = et; eq_len[eq_tail % 256] = n - 4;
                eq_seed[eq_tail % 256] = seed; eq_tail = eq_tail + 1;
            end
            for (i = 0; i < ((flags & F_SHORTPRE) ? 3 : 7); i = i + 1) phy_byte(8'h55, 1'b0);
            phy_byte(8'hD5, 1'b0);
            for (i = 0; i < n; i = i + 1) phy_byte(fb[i], ((flags & F_RXER) != 0) && i == n / 2);
            if ((flags & F_DRIBBLE) && !gmii_mode) begin
                @(negedge rclk); rxd = 8'h0A;
            end
            @(negedge rclk); rx_dv = 0; rx_er = 0; rxd = 0;
            repeat ((gmii_mode ? 1 : 2) * ifg_bytes - 1) @(negedge rclk);
        end
    endtask

    // a PAUSE frame (802.3x) with the given pause time
    task phy_pause(input [47:0] da, input [15:0] quanta, input integer flags);
        integer i; reg [31:0] c;
        begin
            for (i = 0; i < 60; i = i + 1) fb[i] = 8'h00;
            for (i = 0; i < 6; i = i + 1) begin fb[i] = da[8*(5-i) +: 8]; fb[6+i] = PHY_SA[8*(5-i) +: 8]; end
            fb[12] = 8'h88; fb[13] = 8'h08; fb[14] = 8'h00; fb[15] = 8'h01;
            fb[16] = quanta[15:8]; fb[17] = quanta[7:0];
            c = 32'hFFFFFFFF;
            for (i = 0; i < 60; i = i + 1) c = crc_byte(c, fb[i]);
            c = ~c;
            if (flags & F_BADCRC) c = c ^ 32'h00000100;
            fb[60] = c[7:0]; fb[61] = c[15:8]; fb[62] = c[23:16]; fb[63] = c[31:24];
            for (i = 0; i < 7; i = i + 1) phy_byte(8'h55, 1'b0);
            phy_byte(8'hD5, 1'b0);
            for (i = 0; i < 64; i = i + 1) phy_byte(fb[i], 1'b0);
            @(negedge rclk); rx_dv = 0; rxd = 0;
            repeat ((gmii_mode ? 1 : 2) * ifg_bytes - 1) @(negedge rclk);
        end
    endtask

    // ------------------------------------------------------------------ host transmit driver
    integer tq_len [0:255]; integer tq_seed [0:255];
    integer tq_head = 0, tq_tail = 0;

    function [7:0] txbyte(input integer seed, input integer i);
        txbyte = (i == 0) ? 8'h0A : pbyte(seed + 7777, i);
    endfunction

    // send one frame of n bytes; stall > 0 pauses that many clocks in the middle
    task host_send(input integer n, input integer seed, input integer stall, input expect);
        integer i;
        begin
            if (expect) begin
                tq_len[tq_tail % 256] = n; tq_seed[tq_tail % 256] = seed; tq_tail = tq_tail + 1;
            end
            for (i = 0; i < n; i = i + 1) begin
                @(negedge clk); tx_data = txbyte(seed, i); tx_valid = 1; tx_last = (i == n - 1);
                @(posedge clk); while (!tx_ready) @(posedge clk);
                if (stall > 0 && i == n / 2) begin
                    @(negedge clk); tx_valid = 0; repeat (stall) @(negedge clk);
                end
            end
            @(negedge clk); tx_valid = 0; tx_last = 0;
        end
    endtask

    // ------------------------------------------------------------------ PHY transmit monitor
    wire mon_clk = gmii_mode ? gtx_clk : tclk;
    reg [7:0] mb [0:2047];
    integer mn = 0, tx_seen = 0, pause_seen = 0, frag_seen = 0, er_seen = 0;
    integer idle = 1000, min_gap = 100000, first_gap_check = 1, max_idle = 0;
    reg in_frame = 0, nib = 0, mon_er = 0;
    reg [3:0] lo;
    reg [15:0] last_quanta = 0;
    reg expect_frag = 0;                   // collisions are being forced: bad fragments are fine
    reg gap_check = 1;
    time tx_start_time = 0, tx_end_time = 0;
    integer k; reg [31:0] mc; integer dl, el; reg is_pause; reg [47:0] m_da, m_sa;

    task mon_end;
        begin
            mc = 32'hFFFFFFFF; dl = mn - 8;
            for (k = 8; k < mn; k = k + 1) mc = crc_byte(mc, mb[k]);
            if (mon_er) er_seen = er_seen + 1;
            if (mn < 8 || mc !== 32'hDEBB20E3 || mon_er) begin
                frag_seen = frag_seen + 1;
                if (!expect_frag) fail("transmit: bad frame on the line (CRC, TX_ER or too short)");
            end else begin
                for (k = 0; k < 7; k = k + 1) if (mb[k] !== 8'h55) fail("transmit: preamble");
                if (mb[7] !== 8'hD5) fail("transmit: SFD");
                if (dl < 64) fail("transmit: frame shorter than 64 bytes");
                m_da = {mb[8], mb[9], mb[10], mb[11], mb[12], mb[13]};
                m_sa = {mb[14], mb[15], mb[16], mb[17], mb[18], mb[19]};
                is_pause = (m_da == PAUSE_DA) && mb[20] == 8'h88 && mb[21] == 8'h08;
                if (is_pause) begin
                    pause_seen = pause_seen + 1; last_quanta = {mb[24], mb[25]};
                    if (m_sa !== MAC0 || mb[22] !== 8'h00 || mb[23] !== 8'h01 || dl != 64)
                        fail("transmit: malformed PAUSE frame");
                end else if (tq_head == tq_tail) fail("transmit: frame on the line that was not expected");
                else begin
                    el = tq_len[tq_head % 256];
                    if (dl != ((el < 60) ? 60 : el) + 4) begin
                        fail("transmit: length mismatch");
                        if (errors <= 30) $display("   got %0d, expected %0d (+pad+FCS)", dl, el);
                    end else
                        for (k = 0; k < dl - 4; k = k + 1)
                            if (mb[8+k] !== ((k < el) ? txbyte(tq_seed[tq_head % 256], k) : 8'h00)) begin
                                fail("transmit: data mismatch");
                                if (errors <= 30) $display("   byte %0d: got %h", k, mb[8+k]);
                                k = dl;
                            end
                    tq_head = tq_head + 1; tx_seen = tx_seen + 1;
                end
            end
        end
    endtask

    always @(posedge mon_clk) begin
        if (tx_en) begin
            if (!in_frame) begin
                in_frame = 1; mn = 0; nib = 0; mon_er = 0; tx_start_time = $time;
                if (idle > max_idle) max_idle = idle;
                if (!first_gap_check && gap_check) begin
                    if (idle < (gmii_mode ? 12 : 24)) fail("transmit: inter-frame gap shorter than 96 bit times");
                    if ((gmii_mode ? 2 : 1) * idle < min_gap) min_gap = (gmii_mode ? 2 : 1) * idle;
                end
                first_gap_check = 0;
            end
            if (tx_er) mon_er = 1;
            if (gmii_mode) begin
                if (mn < 2048) mb[mn] = txd; mn = mn + 1;
            end else if (!nib) begin lo = txd[3:0]; nib = 1; end
            else begin
                if (mn < 2048) mb[mn] = {txd[3:0], lo}; mn = mn + 1; nib = 0;
            end
            idle = 0;
        end else begin
            if (in_frame) begin in_frame = 0; tx_end_time = $time; mon_end; end
            if (idle < 100000) idle = idle + 1;
        end
    end

    // forced collisions (half duplex): col_left collisions, each col_at byte times into a frame
    integer col_left = 0, col_at = 20, cb;
    always @(posedge tclk) if (col_left > 0 && tx_en && !col) begin
        cb = 0;
        while (cb < 2 * col_at && tx_en) begin @(posedge tclk); cb = cb + 1; end
        if (tx_en) begin
            col = 1; col_left = col_left - 1;
            repeat (6) @(posedge tclk);
            col = 0;
            while (tx_en) @(posedge tclk);
        end
    end

    // ------------------------------------------------------------------ MDIO slave (clause 22)
    // Register 2 of PHY 5 reads 0xC0DE; writes are captured.
    localparam [15:0] PHY_ID = 16'hC0DE;
    reg [63:0] md_sh = 0; integer md_cnt = -1; reg [15:0] phy_wr_data = 0; reg [9:0] phy_wr_addr = 0;
    reg md_read = 0;
    integer md_ones = 0;
    always @(posedge mdc) begin
        if (md_cnt < 0) begin                 // hunting for preamble + start
            if (mdio_line) md_ones = md_ones + 1;
            else begin
                if (md_ones >= 32) md_cnt = 33;   // this was the first start bit (index 32)
                md_ones = 0;
            end
        end else begin
            md_sh = {md_sh[62:0], mdio_line};
            // md_cnt = index of the bit just sampled
            if (md_cnt == 45) md_read = (md_sh[11:10] == 2'b10) && (md_sh[9:5] == 5'd5) && (md_sh[4:0] == 5'd2);
            if (md_read && md_cnt >= 46 && md_cnt <= 62) begin
                #10 phy_drive = 1; phy_bit = (md_cnt == 46) ? 1'b0 : PHY_ID[62 - md_cnt];
            end
            if (md_cnt == 63) begin
                if (!md_read && md_sh[29:28] == 2'b01) begin
                    phy_wr_addr = md_sh[27:18]; phy_wr_data = md_sh[15:0];
                end
                #10 phy_drive = 0; md_read = 0; md_cnt = -1; md_ones = 0;
            end else md_cnt = md_cnt + 1;
        end
    end

    // ------------------------------------------------------------------ expected statistics
    integer x_tx_ok = 0, x_tx_drop = 0, x_tx_col = 0, x_tx_pause = 0, x_rx_ok = 0, x_rx_crc = 0,
            x_rx_len = 0, x_rx_sym = 0, x_rx_drop = 0, x_rx_pause = 0, x_rx_align = 0;

    task check_cnt(input [7:0] a, input integer x, input [8*12-1:0] name);
        reg [15:0] d;
        begin
            reg_rd16(a, d);
            if (d !== x[15:0]) begin
                fail("statistics counter mismatch");
                $display("   %0s: register %0d, test bench %0d", name, d, x);
            end
        end
    endtask
    task check_all_counters;
        begin
            check_cnt(8'h40, x_tx_ok, "tx_ok");       check_cnt(8'h42, x_tx_drop, "tx_drop");
            check_cnt(8'h44, x_tx_col, "tx_col");     check_cnt(8'h46, x_tx_pause, "tx_pause");
            check_cnt(8'h48, x_rx_ok, "rx_ok");       check_cnt(8'h4A, x_rx_crc, "rx_crc");
            check_cnt(8'h4C, x_rx_len, "rx_len");     check_cnt(8'h4E, x_rx_sym, "rx_sym");
            check_cnt(8'h50, x_rx_drop, "rx_drop");   check_cnt(8'h52, x_rx_pause, "rx_pause");
            check_cnt(8'h54, x_rx_align, "rx_align");
        end
    endtask

    task wait_tx_idle;      // every expected frame has been seen on the line
        integer n;
        begin
            n = 0;
            while ((tq_head != tq_tail || in_frame) && n < 4000000) begin @(posedge clk); n = n + 1; end
            if (n >= 4000000) fail("timeout waiting for transmit frames");
            repeat (40) @(posedge clk);
        end
    endtask
    task wait_rx_idle;      // every expected frame has reached the host
        integer n;
        begin
            n = 0;
            while (eq_head != eq_tail && n < 4000000) begin @(posedge clk); n = n + 1; end
            if (n >= 4000000) fail("timeout waiting for received frames");
            repeat (40) @(posedge clk);
        end
    endtask

    // ------------------------------------------------------------------ tests
    reg [7:0] d8; reg [15:0] d16; reg [31:0] c0; integer i, j, n0, s0; time t0;
    integer rx_stream_done;

    task test_tx(input integer base);
        begin
            host_send(1, base + 1, 0, 1);    host_send(45, base + 2, 0, 1);  host_send(59, base + 3, 0, 1);
            host_send(60, base + 4, 0, 1);   host_send(61, base + 5, 0, 1);  host_send(64, base + 6, 0, 1);
            host_send(333, base + 7, 0, 1);  host_send(1514, base + 8, 0, 1); host_send(62, base + 9, 0, 1);
            x_tx_ok = x_tx_ok + 9;
            wait_tx_idle;
        end
    endtask

    task test_rx(input integer base);
        begin
            phy_frame(MAC0, 16'h0800, 64, base + 1, 0, 1);    phy_frame(MAC0, 16'h0800, 65, base + 2, 0, 1);
            phy_frame(BCAST, 16'h0806, 66, base + 3, 0, 1);   phy_frame(MAC0, 16'h0800, 67, base + 4, 0, 1);
            phy_frame(MAC0, 16'h0800, 68, base + 5, F_SHORTPRE, 1);
            phy_frame(MAC0, 16'h86DD, 301, base + 6, 0, 1);   phy_frame(MAC0, 16'h0800, 1518, base + 7, 0, 1);
            x_rx_ok = x_rx_ok + 7;
            // bad frames: none may reach the host
            phy_frame(MAC0, 16'h0800, 100, base + 8, F_BADCRC, 0);  x_rx_crc = x_rx_crc + 1;
            phy_frame(MAC0, 16'h0800, 40, base + 9, 0, 0);          x_rx_len = x_rx_len + 1;
            phy_frame(MAC0, 16'h0800, 1519, base + 10, 0, 0);       x_rx_len = x_rx_len + 1;
            phy_frame(MAC0, 16'h0800, 200, base + 11, F_RXER, 0);   x_rx_sym = x_rx_sym + 1;
            if (!gmii_mode) begin
                phy_frame(MAC0, 16'h0800, 90, base + 12, F_DRIBBLE, 1);            x_rx_ok = x_rx_ok + 1;
                phy_frame(MAC0, 16'h0800, 91, base + 13, F_DRIBBLE | F_BADCRC, 0); x_rx_align = x_rx_align + 1;
            end
            phy_frame(MAC0, 16'h0800, 64, base + 14, 0, 1);  x_rx_ok = x_rx_ok + 1;
            wait_rx_idle;
        end
    endtask

    initial begin
        // the CRC function against the published check value
        c0 = 32'hFFFFFFFF;
        for (i = 0; i < 9; i = i + 1) c0 = crc_byte(c0, 8'h31 + i);
        if (~c0 !== 32'hCBF43926) fail("test bench CRC function is wrong");

        repeat (8) @(posedge clk); rst_n = 1; repeat (20) @(posedge clk);

        reg_rd(8'h7F, d8); if (d8 !== 8'h20) fail("version register");
        set_mac(8'h00, MAC0);
        reg_rd(8'h03, d8); if (d8 !== 8'hCC) fail("address register read back");
        reg_wr(8'h06, 8'h03);                     // TX and RX on, MII, full duplex

        // ---- 1. MII transmit: lengths around the padding limit, maximum length
        $display("[%0t] MII transmit", $time);
        rdy_mode = 2;
        test_tx(100);

        // ---- 2. oversize transmit frame is dropped, the next one is fine
        host_send(1515, 120, 0, 0); x_tx_drop = x_tx_drop + 1;
        host_send(70, 121, 0, 1);   x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;

        // ---- 3. store and forward: nothing leaves while the host is still writing the frame
        $display("[%0t] store and forward", $time);
        n0 = tx_seen;
        fork
            host_send(200, 130, 6000, 1);
            begin
                repeat (5000) @(posedge clk);
                if (tx_en || tx_seen != n0) fail("transmit started before the frame was complete");
            end
        join
        x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;

        // ---- 4. transmit buffer fills up while TX is off, then drains in order
        reg_wr(8'h06, 8'h02);
        fork
            begin
                for (i = 0; i < 6; i = i + 1) host_send(400 + i, 140 + i, 0, 1);
                x_tx_ok = x_tx_ok + 6;
            end
            begin
                repeat (60000) @(posedge clk);
                if (tx_ready) fail("transmit buffer did not fill up");
                reg_rd(8'h14, d8); if (d8 < 8'd120) fail("transmit level register");
                if (tx_seen != n0 + 1) fail("transmitted while TX was disabled");
                reg_wr(8'h06, 8'h03);
            end
        join
        wait_tx_idle;

        // ---- 5. MII receive: good frames, bad frames, statistics
        $display("[%0t] MII receive", $time);
        test_rx(200);

        // ---- 6. address filter
        $display("[%0t] address filter", $time);
        phy_frame(OTHER, 16'h0800, 80, 301, 0, 0);
        phy_frame(MCAST, 16'h0800, 80, 302, 0, 0);
        phy_frame(MAC2,  16'h0800, 80, 303, 0, 0);
        set_mac(8'h20, MAC2); reg_wr(8'h15, 8'h02);                 // exact address 2
        phy_frame(MAC2,  16'h0800, 81, 304, 0, 1); x_rx_ok = x_rx_ok + 1;
        reg_wr(8'h15, 8'h00);
        phy_frame(MAC2,  16'h0800, 82, 305, 0, 0);
        // hash filter: the bit for MCAST
        c0 = 32'hFFFFFFFF;
        for (i = 0; i < 6; i = i + 1) c0 = crc_byte(c0, MCAST[8*(5-i) +: 8]);
        c0 = ~c0;
        reg_wr(8'h30 + c0[31:29], 8'h01 << c0[28:26]);
        reg_wr(8'h06, 8'h13);
        phy_frame(MCAST, 16'h0800, 83, 306, 0, 1); x_rx_ok = x_rx_ok + 1;
        phy_frame(48'h01_00_5E_00_00_01, 16'h0800, 84, 307, 0, 0);  // another group, another bit
        reg_wr(8'h06, 8'h0B);                                       // all multicast
        phy_frame(48'h01_00_5E_00_00_01, 16'h0800, 85, 308, 0, 1); x_rx_ok = x_rx_ok + 1;
        reg_wr(8'h06, 8'h07);                                       // promiscuous
        phy_frame(OTHER, 16'h0800, 86, 309, 0, 1); x_rx_ok = x_rx_ok + 1;
        reg_wr(8'h06, 8'h03);
        phy_frame(OTHER, 16'h0800, 87, 310, 0, 0);
        wait_rx_idle;

        // ---- 7. interrupt
        reg_wr(8'h08, 8'hFF); reg_wr(8'h09, 8'h01);
        repeat (4) @(posedge clk); if (irq) fail("irq high after clearing");
        phy_frame(MAC0, 16'h0800, 64, 320, 0, 1); x_rx_ok = x_rx_ok + 1;
        wait_rx_idle;
        if (!irq) fail("no interrupt for a received frame");
        reg_rd(8'h08, d8); if (!d8[0]) fail("irq status bit 0");
        reg_wr(8'h08, 8'h01); repeat (4) @(posedge clk); if (irq) fail("irq not cleared");
        reg_wr(8'h09, 8'h00);

        // ---- 8. PAUSE received: transmission waits for the pause time
        $display("[%0t] flow control", $time);
        reg_wr(8'h07, 8'h01);
        phy_pause(PAUSE_DA, 16'd40, 0); x_rx_pause = x_rx_pause + 1;
        t0 = $time;
        host_send(64, 400, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        // 40 quanta of 512 bit times at 100 Mbit/s = 204.8 us after the PAUSE frame
        if (tx_start_time - t0 < 190000) fail("transmit did not wait for the pause time");
        if (tx_start_time - t0 > 230000) fail("transmit waited longer than the pause time");
        // a PAUSE frame with a bad CRC is ignored
        phy_pause(PAUSE_DA, 16'd4000, F_BADCRC); x_rx_crc = x_rx_crc + 1;
        t0 = $time;
        host_send(64, 403, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_start_time - t0 > 30000) fail("a PAUSE frame with a bad CRC was obeyed");
        // a pause time of 0 ends the pause
        phy_pause(PAUSE_DA, 16'd4000, 0); x_rx_pause = x_rx_pause + 1;
        phy_pause(MAC0, 16'd0, 0);        x_rx_pause = x_rx_pause + 1;
        t0 = $time;
        host_send(64, 401, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_start_time - t0 > 30000) fail("pause time 0 did not end the pause");
        // with flow control off, the PAUSE frame is just a frame for another address
        reg_wr(8'h07, 8'h00);
        phy_pause(PAUSE_DA, 16'd4000, 0);
        host_send(64, 402, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;

        // ---- 9. PAUSE sent: the receive buffer passes the high watermark
        reg_wr(8'h0A, 8'd40); reg_wr(8'h0B, 8'd10); reg_wr(8'h07, 8'h02);
        rdy_mode = 0;
        n0 = pause_seen;
        for (i = 0; i < 4; i = i + 1) begin phy_frame(MAC0, 16'h0800, 120, 410 + i, 0, 1); x_rx_ok = x_rx_ok + 1; end
        repeat (4000) @(posedge clk);
        if (pause_seen != n0 + 1 || last_quanta !== 16'hFFFF) fail("no XOFF PAUSE frame at the high watermark");
        rdy_mode = 1;
        wait_rx_idle;
        repeat (4000) @(posedge clk);
        if (pause_seen != n0 + 2 || last_quanta !== 16'h0000) fail("no XON PAUSE frame at the low watermark");
        x_tx_pause = x_tx_pause + 2;
        reg_wr(8'h07, 8'h00);

        // ---- 10. receive buffer overflow: the frame that does not fit is dropped whole
        rdy_mode = 0;
        phy_frame(MAC0, 16'h0800, 1518, 420, 0, 1); x_rx_ok = x_rx_ok + 1;
        phy_frame(MAC0, 16'h0800, 1000, 421, 0, 0); x_rx_drop = x_rx_drop + 1;
        phy_frame(MAC0, 16'h0800, 300, 422, 0, 1);  x_rx_ok = x_rx_ok + 1;
        reg_rd(8'h13, d8); if (d8 < 8'd110) fail("receive level register");
        rdy_mode = 2;
        wait_rx_idle;
        phy_frame(MAC0, 16'h0800, 64, 423, 0, 1);   x_rx_ok = x_rx_ok + 1;
        wait_rx_idle;

        // ---- 10b. buffers filled to the last word. A 60-byte frame takes 16 words with its
        // header, and 32 of them are exactly the 512 words of a buffer. Receive: 32 frames
        // with the host not reading, two more must be dropped whole. Transmit: 32 frames
        // with the transmitter off, the 33rd must wait instead of overwriting the first.
        $display("[%0t] buffers filled exactly", $time);
        rdy_mode = 0;
        for (i = 0; i < 32; i = i + 1) begin phy_frame(MAC0, 16'h0800, 64, 430 + i, 0, 1); x_rx_ok = x_rx_ok + 1; end
        for (i = 0; i < 2; i = i + 1) begin phy_frame(MAC0, 16'h0800, 64, 470 + i, 0, 0); x_rx_drop = x_rx_drop + 1; end
        rdy_mode = 2;
        wait_rx_idle;
        reg_wr(8'h06, 8'h02);
        fork
            for (i = 0; i < 33; i = i + 1) begin host_send(60, 1430 + i, 0, 1); x_tx_ok = x_tx_ok + 1; end
            begin repeat (3000) @(posedge clk); reg_wr(8'h06, 8'h03); end
        join
        wait_tx_idle;

        // ---- 11. both directions at once
        $display("[%0t] both directions", $time);
        fork
            for (i = 0; i < 12; i = i + 1) begin host_send(64 + 37 * i, 500 + i, 0, 1); x_tx_ok = x_tx_ok + 1; end
            for (j = 0; j < 12; j = j + 1) begin phy_frame(MAC0, 16'h0800, 64 + 41 * j, 520 + j, 0, 1); x_rx_ok = x_rx_ok + 1; end
        join
        wait_tx_idle; wait_rx_idle;
        check_all_counters;

        // ---- 12. half duplex: deferral, collision and retry, late collision, 16 attempts
        $display("[%0t] half duplex", $time);
        reg_wr(8'h06, 8'h00); half_mode = 1; reg_wr(8'h06, 8'h23);
        crs_force = 1; n0 = tx_seen;
        host_send(64, 600, 0, 1); x_tx_ok = x_tx_ok + 1;
        repeat (3000) @(posedge clk);
        if (tx_en || tx_seen != n0) fail("transmitted while the carrier was busy");
        crs_force = 0; t0 = $time;
        wait_tx_idle;
        if (tx_start_time - t0 < 960) fail("no inter-frame gap after the carrier went away");
        expect_frag = 1;
        col_at = 20; col_left = 3;                       // three collisions, then success
        host_send(100, 601, 0, 1); x_tx_ok = x_tx_ok + 1; x_tx_col = x_tx_col + 3;
        wait_tx_idle;
        if (col_left != 0 || frag_seen != 3) fail("collision retry");
        col_at = 3; col_left = 1;                        // collision inside the preamble
        host_send(100, 602, 0, 1); x_tx_ok = x_tx_ok + 1; x_tx_col = x_tx_col + 1;
        wait_tx_idle;
        col_at = 90; col_left = 1;                       // late collision: dropped, not retried
        n0 = tx_seen;
        host_send(200, 603, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 1;
        host_send(64, 604, 0, 1);  x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_seen != n0 + 1) fail("late collision");
        // a collision in the FCS (76 bytes on the line with the preamble): the frame counts
        // as lost, like any late collision. A collision that is first seen while the last two
        // bytes leave the pins is not forced here: the MAC counts it the same way, but its jam
        // then follows one byte time after the frame instead of directly (see the README)
        col_at = 73; col_left = 1; n0 = tx_seen;
        host_send(64, 607, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 1;
        host_send(64, 608, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (col_left != 0 || tx_seen != n0 + 1) fail("collision at the end of a frame");
        col_at = 30; col_left = 16;                      // 16 collisions: given up
        n0 = tx_seen; max_idle = 0;
        host_send(64, 605, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 16;
        host_send(64, 606, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (col_left != 0 || tx_seen != n0 + 1) fail("excessive collisions");
        // the waits between the attempts are random numbers of slot times (128 TX clocks)
        if (max_idle < 10 * 128) fail("no backoff between the attempts");
        expect_frag = 0;
        // receive still works in half duplex
        phy_frame(MAC0, 16'h0800, 64, 610, 0, 1); x_rx_ok = x_rx_ok + 1;
        wait_rx_idle;
        reg_wr(8'h06, 8'h00); half_mode = 0;
        check_all_counters;

        // ---- 13. gigabit: GMII, 125 MHz
        $display("[%0t] GMII", $time);
        repeat (20) @(posedge clk);
        gap_check = 0; first_gap_check = 1; rhalf = 4.001; gmii_mode = 1;
        reg_wr(8'h06, 8'h40); repeat (20) @(posedge clk); reg_wr(8'h06, 8'h43);
        gap_check = 1;
        test_tx(700);
        // The 8-bit host stream carries 400 Mbit/s at a 50 MHz host clock, so sustained
        // gigabit reception needs gaps (or PAUSE); a burst has to fit into the 2 KB buffer.
        rdy_mode = 1; ifg_bytes = 4000;
        test_rx(720);
        ifg_bytes = 12;                                   // back-to-back burst at the minimum gap
        for (j = 0; j < 6; j = j + 1) begin phy_frame(MAC0, 16'h0800, 64 + 90 * j, 730 + j, 0, 1); x_rx_ok = x_rx_ok + 1; end
        wait_rx_idle;
        rdy_mode = 2;
        fork
            for (i = 0; i < 20; i = i + 1) begin host_send(60 + 53 * i, 740 + i, 0, 1); x_tx_ok = x_tx_ok + 1; end
            for (j = 0; j < 20; j = j + 1) begin
                ifg_bytes = 4 * (64 + 67 * j);
                phy_frame(MAC0, 16'h0800, 64 + 67 * j, 770 + j, 0, 1); x_rx_ok = x_rx_ok + 1;
            end
        join
        ifg_bytes = 12;
        wait_tx_idle; wait_rx_idle;
        // flow control at gigabit speed
        reg_wr(8'h07, 8'h01);
        phy_pause(PAUSE_DA, 16'd100, 0); x_rx_pause = x_rx_pause + 1;
        t0 = $time;
        host_send(64, 800, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_start_time - t0 < 49000 || tx_start_time - t0 > 56000) fail("gigabit pause time");
        reg_wr(8'h07, 8'h00);
        reg_wr(8'h06, 8'h40);
        check_all_counters;

        // ---- 14. MDIO read of PHY 5 register 2, then a write
        reg_wr(8'h0C, 8'd5); reg_wr(8'h0D, 8'd2); reg_wr(8'h10, 8'h01);
        reg_rd(8'h10, d8); if (d8[0] !== 1'b1) fail("MDIO busy not set");
        d8 = 1; while (d8[0]) reg_rd(8'h10, d8);
        reg_rd(8'h11, d16[7:0]); reg_rd(8'h12, d16[15:8]);
        if (d16 !== PHY_ID) begin fail("MDIO read data"); $display("  got %h", d16); end
        reg_wr(8'h0D, 8'd17); reg_wr(8'h0E, 8'h5A); reg_wr(8'h0F, 8'hA5); reg_wr(8'h10, 8'h02);
        d8 = 1; while (d8[0]) reg_rd(8'h10, d8);
        if (phy_wr_addr !== {5'd5, 5'd17} || phy_wr_data !== 16'hA55A) fail("MDIO write");
        reg_rd(8'h08, d8); if (!d8[5]) fail("MDIO interrupt status");

        // ---- 15. counters clear
        reg_wr(8'h07, 8'h04);
        reg_rd16(8'h48, d16); if (d16 !== 16'd0) fail("counter clear");

        $display("frames on the line: %0d sent, %0d PAUSE, %0d collision fragments; frames to the host: %0d",
                 tx_seen, pause_seen, frag_seen, rx_seen);
        $display("smallest gap between transmitted frames: %0d bit times (MII nibbles x4 / GMII bytes x8)", min_gap * 4);
        if (errors == 0) $display("RESULT: PASS");
        else             $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    always #2_000_000 $fflush;          // keep the log file current

    initial begin
        #60_000_000;                    // the complete test takes 26 ms
        $display("RESULT: FAIL (watchdog, simulation hung)");
        $finish;
    end
endmodule
