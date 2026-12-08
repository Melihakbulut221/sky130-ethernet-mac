// Self-checking test bench for eth_mac_top (version 3): an AXI4-Stream/APB host model on one
// side, a PHY model (MII and GMII) and an MDIO slave on the other. Every frame is checked
// byte by byte against what was sent, the receive flags (tuser) against a reference model in
// this file, and the statistics registers against the test bench's own counts.
// The CRC function is anchored to the published check value of CRC-32 (0xCBF43926), the
// checksum function to the worked example of RFC 1071.
//
// Prints "RESULT: PASS" or "RESULT: FAIL". Runs on RTL and on the gate-level netlist (no
// hierarchical references into the design).
`timescale 1ns/1ps
module tb_eth_mac3;
    // ------------------------------------------------------------------ clocks
    reg clk = 0, tclk = 0, rclk = 0, c125 = 0, rst_n = 0;
    real rhalf = 20.01;                    // RX_CLK half period: 25 MHz (MII) or 125 MHz (GMII)
    always #10 clk  = ~clk;
    always #20 tclk = ~tclk;
    always #4  c125 = ~c125;
    initial begin #7; forever #(rhalf) rclk = ~rclk; end

    // ------------------------------------------------------------------ DUT
    reg  [31:0] s_tdata = 0; reg [3:0] s_tkeep = 0; reg s_tlast = 0, s_tvalid = 0; wire s_tready;
    reg  [2:0]  s_tuser = 0;
    wire [31:0] m_tdata; wire [3:0] m_tkeep; wire m_tlast, m_tvalid; reg m_tready = 0; wire [7:0] m_tuser;
    reg  [7:0]  paddr = 0, pwdata = 0; reg psel = 0, penable = 0, pwrite = 0;
    wire [7:0]  prdata; wire pready, irq, pps;
    wire gtx_clk; wire [7:0] txd; wire tx_en, tx_er;
    reg  [7:0] rxd = 0; reg rx_dv = 0, rx_er = 0, col = 0, crs_force = 0;
    reg  half_mode = 0, gmii_mode = 0;
    realtime t_c125 = 0, d_gtx = 0, d_txd = 0;      // delay measurement of the run with SDF delays
    wire crs = crs_force | (half_mode & tx_en);
    wire mdc, mdio_o, mdio_oe; reg phy_drive = 0, phy_bit = 1;
    wire mdio_line = mdio_oe ? mdio_o : (phy_drive ? phy_bit : 1'b1);   // pulled up

    eth_mac_top dut (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(s_tdata), .s_axis_tkeep(s_tkeep), .s_axis_tlast(s_tlast),
        .s_axis_tvalid(s_tvalid), .s_axis_tready(s_tready), .s_axis_tuser(s_tuser),
        .m_axis_tdata(m_tdata), .m_axis_tkeep(m_tkeep), .m_axis_tlast(m_tlast),
        .m_axis_tvalid(m_tvalid), .m_axis_tready(m_tready), .m_axis_tuser(m_tuser),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .irq(irq), .pps(pps),
        .gmii_tx_clk(tclk), .clk125(c125), .gmii_gtx_clk(gtx_clk),
        .gmii_txd(txd), .gmii_tx_en(tx_en), .gmii_tx_er(tx_er),
        .gmii_rx_clk(rclk), .gmii_rxd(rxd), .gmii_rx_dv(rx_dv), .gmii_rx_er(rx_er),
        .gmii_col(col), .gmii_crs(crs),
        .mdc(mdc), .mdio_i(mdio_line), .mdio_o(mdio_o), .mdio_oe(mdio_oe),
        .scan_en(1'b0), .test_mode(1'b0)
    );

    // ------------------------------------------------------------------ helpers
    integer errors = 0;
    task fail(input [8*64-1:0] msg);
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

    // ones'-complement sum with end-around carry (RFC 1071)
    function [15:0] fold(input [31:0] s);
        reg [31:0] t;
        begin
            t = (s & 32'hFFFF) + (s >> 16);
            t = (t & 32'hFFFF) + (t >> 16);
            fold = t[15:0];
        end
    endfunction

    localparam [47:0] MAC0 = 48'h02_AA_BB_CC_DD_01, MAC2 = 48'h02_AA_BB_CC_DD_22,
                      BCAST = 48'hFF_FF_FF_FF_FF_FF, MCAST = 48'h01_00_5E_00_00_FB,
                      OTHER = 48'h02_99_99_99_99_99, PAUSE_DA = 48'h01_80_C2_00_00_01,
                      PHY_SA = 48'h02_11_22_33_44_55, PTP_DA = 48'h01_1B_19_00_00_00;

    // ------------------------------------------------------------------ registers (APB)
    time wr_edge = 0;                      // clock edge at which the last write took effect
    task reg_wr(input [7:0] a, input [7:0] d);
        begin
            @(negedge clk); paddr = a; pwdata = d; pwrite = 1; psel = 1; penable = 0;
            @(negedge clk); penable = 1;
            @(posedge clk); wr_edge = $time;
            if (!pready) fail("APB: pready low");
            @(negedge clk); psel = 0; penable = 0; pwrite = 0;
        end
    endtask
    task reg_rd(input [7:0] a, output [7:0] d);
        begin
            @(negedge clk); paddr = a; pwrite = 0; psel = 1; penable = 0;
            @(negedge clk); penable = 1;
            #9 d = prdata;                 // just before the edge that ends the access phase
            @(negedge clk); psel = 0; penable = 0;
        end
    endtask
    task reg_rd16(input [7:0] a, output [15:0] d);
        begin
            reg_rd(a, d[7:0]); reg_rd(a + 8'd1, d[15:8]);
        end
    endtask
    task reg_rd32(input [7:0] a, output [31:0] d);
        begin
            reg_rd(a, d[7:0]); reg_rd(a + 8'd1, d[15:8]); reg_rd(a + 8'd2, d[23:16]); reg_rd(a + 8'd3, d[31:24]);
        end
    endtask
    task reg_wr32(input [7:0] a, input [31:0] d);
        begin
            reg_wr(a, d[7:0]); reg_wr(a + 8'd1, d[15:8]); reg_wr(a + 8'd2, d[23:16]); reg_wr(a + 8'd3, d[31:24]);
        end
    endtask
    task set_mac(input [7:0] base, input [47:0] m);
        integer i;
        begin
            for (i = 0; i < 6; i = i + 1) reg_wr(base + i, m[8*(5-i) +: 8]);
        end
    endtask

    // ------------------------------------------------------------------ frame work buffers
    reg [7:0] fb [0:2047];                 // frame for the receive pins
    reg [7:0] hb [0:2047];                 // frame for the host transmit stream

    // IPv4 + UDP/TCP frame into fb or hb. plen = payload bytes behind the UDP/TCP header.
    // ck: 0 = checksum fields zero, 1 = correct checksums (the test bench's own arithmetic)
    task build_ip(input which, input [47:0] da, input [7:0] sa0, input vlan, input [7:0] proto,
                  input integer plen, input integer seed, input ck, output integer n);
        integer off, hl, tl, k; reg [31:0] s; reg [15:0] c;
        reg [7:0] b [0:2047];
        begin
            for (k = 0; k < 6; k = k + 1) begin b[k] = da[8*(5-k) +: 8]; b[6+k] = PHY_SA[8*(5-k) +: 8]; end
            b[6] = sa0;
            off = 14;
            if (vlan) begin b[12] = 8'h81; b[13] = 8'h00; b[14] = 8'h60; b[15] = 8'h2A; off = 18; end
            b[off-2] = 8'h08; b[off-1] = 8'h00;
            hl = (proto == 8'd6) ? 20 : 8;
            tl = 20 + hl + plen;
            b[off+0] = 8'h45; b[off+1] = 8'h00; b[off+2] = tl[15:8]; b[off+3] = tl[7:0];
            b[off+4] = pbyte(seed, 1); b[off+5] = pbyte(seed, 2); b[off+6] = 8'h40; b[off+7] = 8'h00;
            b[off+8] = 8'd64; b[off+9] = proto; b[off+10] = 8'h00; b[off+11] = 8'h00;
            b[off+12] = 8'd10; b[off+13] = 8'd1; b[off+14] = pbyte(seed, 3); b[off+15] = pbyte(seed, 4);
            b[off+16] = 8'd10; b[off+17] = 8'd2; b[off+18] = pbyte(seed, 5); b[off+19] = pbyte(seed, 6);
            for (k = 0; k < hl + plen; k = k + 1) b[off+20+k] = pbyte(seed, 100 + k);
            if (proto == 8'd6) begin
                b[off+20+12] = 8'h50; b[off+20+16] = 8'h00; b[off+20+17] = 8'h00;
            end else begin
                b[off+20+4] = (hl + plen) >> 8; b[off+20+5] = (hl + plen);
                b[off+20+6] = 8'h00; b[off+20+7] = 8'h00;
            end
            n = off + tl;
            if (ck) begin
                s = 0;
                for (k = 0; k < 20; k = k + 2) s = s + {b[off+k], b[off+k+1]};
                c = ~fold(s); b[off+10] = c[15:8]; b[off+11] = c[7:0];
                s = {8'h00, proto} + (hl + plen);
                for (k = 12; k < 20; k = k + 2) s = s + {b[off+k], b[off+k+1]};
                for (k = 0; k < hl + plen; k = k + 2)
                    s = s + {b[off+20+k], (k + 1 < hl + plen) ? b[off+20+k+1] : 8'h00};
                c = ~fold(s);
                if (proto == 8'd17 && c == 16'h0000) c = 16'hFFFF;
                if (proto == 8'd6) begin b[off+20+16] = c[15:8]; b[off+20+17] = c[7:0]; end
                else               begin b[off+20+6]  = c[15:8]; b[off+20+7]  = c[7:0]; end
            end
            for (k = 0; k < n; k = k + 1) if (which) hb[k] = b[k]; else fb[k] = b[k];
            for (k = n; k < 60; k = k + 1) if (!which) fb[k] = 8'h00;      // padding on the wire
        end
    endtask
    // length on the wire, without FCS, of a frame with n bytes
    function integer fl(input integer n);
        fl = (n < 60) ? 60 : n;
    endfunction

    // what the receive flags must be for the frame in fb (len = bytes without FCS)
    function [7:0] calc_user(input integer len);
        integer off, tl, seg, k; reg [31:0] s; reg vl, bc, mc, pt, ip, ipok, l4, l4ok; reg [15:0] et;
        begin
            bc = (fb[0] & fb[1] & fb[2] & fb[3] & fb[4] & fb[5]) == 8'hFF;
            mc = fb[0][0] & ~bc;
            vl = (fb[12] == 8'h81) && (fb[13] == 8'h00);
            off = vl ? 18 : 14;
            et = {fb[off-2], fb[off-1]};
            pt = (et == 16'h88F7);
            ip = (et == 16'h0800) && (fb[off] == 8'h45) && (len >= off + 20);
            ipok = 0; l4 = 0; l4ok = 0;
            if (ip) begin
                s = 0;
                for (k = 0; k < 20; k = k + 2) s = s + {fb[off+k], fb[off+k+1]};
                ipok = (fold(s) == 16'hFFFF);
                tl = {fb[off+2], fb[off+3]}; seg = tl - 20;
                if ((fb[off+9] == 8'd6 || fb[off+9] == 8'd17) && ({fb[off+6], fb[off+7]} & 16'h3FFF) == 16'h0
                    && tl >= 20 && len >= off + tl
                    && !(fb[off+9] == 8'd17 && {fb[off+26], fb[off+27]} == 16'h0)) begin
                    l4 = 1;
                    s = {8'h00, fb[off+9]} + seg;
                    for (k = 12; k < 20; k = k + 2) s = s + {fb[off+k], fb[off+k+1]};
                    for (k = 0; k < seg; k = k + 2)
                        s = s + {fb[off+20+k], (k + 1 < seg) ? fb[off+20+k+1] : 8'h00};
                    l4ok = (fold(s) == 16'hFFFF);
                end
            end
            calc_user = {l4ok, l4, ipok, ip, pt, vl, mc, bc};
        end
    endfunction

    // ------------------------------------------------------------------ host receive side
    reg [7:0] eq_mem [0:64*2048-1]; integer eq_len [0:63]; reg [7:0] eq_user [0:63];
    integer eq_head = 0, eq_tail = 0, rpos = 0, rx_seen = 0;
    integer rdy_mode = 1;                  // 0 stall, 1 always ready, 2 random
    reg [31:0] lfsr = 32'hC0FFEE11;
    always @(negedge clk) begin
        lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        m_tready = (rdy_mode == 1) || (rdy_mode == 2 && lfsr[3:0] < 4'd11);
    end

    integer re, rb, rnb; reg [7:0] last_user = 0;
    always @(posedge clk) if (m_tvalid && m_tready) begin
        rnb = m_tkeep[3] ? 4 : m_tkeep[2] ? 3 : m_tkeep[1] ? 2 : 1;
        if (m_tkeep !== 4'hF && m_tkeep !== 4'h7 && m_tkeep !== 4'h3 && m_tkeep !== 4'h1) fail("m_axis: tkeep pattern");
        if (!m_tlast && m_tkeep !== 4'hF) fail("m_axis: tkeep not all ones before tlast");
        if (eq_head == eq_tail) begin
            if (rpos == 0) fail("host received a frame that was not expected");
        end else begin
            re = eq_head % 64;
            for (rb = 0; rb < rnb; rb = rb + 1)
                if (m_tdata[8*rb +: 8] !== eq_mem[re*2048 + rpos + rb]) begin
                    fail("host receive data mismatch");
                    if (errors <= 12) $display("   frame %0d byte %0d: got %h, expected %h", rx_seen, rpos + rb,
                                               m_tdata[8*rb +: 8], eq_mem[re*2048 + rpos + rb]);
                end
            if (m_tuser !== eq_user[re] && (rpos == 0 || m_tlast)) begin
                fail("host receive: tuser flags");
                if (errors <= 12) $display("   frame %0d: got %b, expected %b", rx_seen, m_tuser, eq_user[re]);
            end
            if (m_tlast && rpos + rnb != eq_len[re]) begin
                fail("host receive length mismatch");
                if (errors <= 30) $display("   frame %0d: got %0d bytes, expected %0d", rx_seen, rpos + rnb, eq_len[re]);
            end
            if (!m_tlast && rpos + 4 >= eq_len[re]) fail("host receive: tlast missing");
        end
        if (m_tlast) begin
            rpos = 0; rx_seen = rx_seen + 1; last_user = m_tuser;
            if (eq_head != eq_tail) eq_head = eq_head + 1;
        end else rpos = rpos + 4;
    end

    // ------------------------------------------------------------------ PHY receive driver
    localparam F_BADCRC = 1, F_RXER = 2, F_DRIBBLE = 4, F_SHORTPRE = 8;
    integer ifg_bytes = 12;
    time rx_sfd_time = 0;                  // when the last SFD was put on the receive pins

    function [7:0] rxbyte(input [47:0] da, input [15:0] et, input integer seed, input integer i);
        begin
            if (i < 6)        rxbyte = da[8*(5-i) +: 8];
            else if (i < 12)  rxbyte = PHY_SA[8*(11-i) +: 8];
            else if (i == 12) rxbyte = et[15:8];
            else if (i == 13) rxbyte = et[7:0];
            else if (i == 14 || i == 18) rxbyte = pbyte(seed, i) | 8'h80;   // never an IPv4 header
            else              rxbyte = pbyte(seed, i);
        end
    endfunction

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

    // the frame in fb (n bytes with room for the FCS at the end) on the receive pins
    task phy_send(input integer n, input integer flags, input expect);
        integer i; reg [31:0] c;
        begin
            c = 32'hFFFFFFFF;
            for (i = 0; i < n - 4; i = i + 1) c = crc_byte(c, fb[i]);
            c = ~c;
            if (flags & F_BADCRC) c = c ^ 32'h00010000;
            fb[n-4] = c[7:0]; fb[n-3] = c[15:8]; fb[n-2] = c[23:16]; fb[n-1] = c[31:24];
            if (expect) begin
                for (i = 0; i < n - 4; i = i + 1) eq_mem[(eq_tail % 64) * 2048 + i] = fb[i];
                eq_len[eq_tail % 64] = n - 4; eq_user[eq_tail % 64] = calc_user(n - 4);
                eq_tail = eq_tail + 1;
            end
            for (i = 0; i < ((flags & F_SHORTPRE) ? 3 : 7); i = i + 1) phy_byte(8'h55, 1'b0);
            phy_byte(8'hD5, 1'b0);
            rx_sfd_time = $time;
            for (i = 0; i < n; i = i + 1) phy_byte(fb[i], ((flags & F_RXER) != 0) && i == n / 2);
            if ((flags & F_DRIBBLE) && !gmii_mode) begin
                @(negedge rclk); rxd = 8'h0A;
            end
            @(negedge rclk); rx_dv = 0; rx_er = 0; rxd = 0;
            repeat ((gmii_mode ? 1 : 2) * ifg_bytes - 1) @(negedge rclk);
        end
    endtask

    // one frame with a pseudo-random payload: total length n with FCS
    task phy_frame(input [47:0] da, input [15:0] et, input integer n, input integer seed,
                   input integer flags, input expect);
        integer i;
        begin
            for (i = 0; i < n - 4; i = i + 1) fb[i] = rxbyte(da, et, seed, i);
            phy_send(n, flags, expect);
        end
    endtask

    // a PAUSE frame (802.3x) with the given pause time
    task phy_pause(input [47:0] da, input [15:0] quanta, input integer flags);
        integer i;
        begin
            for (i = 0; i < 60; i = i + 1) fb[i] = 8'h00;
            for (i = 0; i < 6; i = i + 1) begin fb[i] = da[8*(5-i) +: 8]; fb[6+i] = PHY_SA[8*(5-i) +: 8]; end
            fb[12] = 8'h88; fb[13] = 8'h08; fb[14] = 8'h00; fb[15] = 8'h01;
            fb[16] = quanta[15:8]; fb[17] = quanta[7:0];
            phy_send(64, flags, 0);
        end
    endtask

    // low power idle on the receive pins for a number of RX clocks
    task phy_lpi(input integer cycles);
        begin
            @(negedge rclk); rx_dv = 0; rx_er = 1; rxd = 8'h01;
            repeat (cycles) @(negedge rclk);
            rx_er = 0; rxd = 0;
            repeat (40) @(negedge rclk);
        end
    endtask

    // ------------------------------------------------------------------ host transmit driver
    // expected frames per queue; byte 6 of every frame is E0h + queue, so that the monitor
    // knows which list a frame on the line belongs to
    reg [7:0] tq_mem [0:256*2048-1]; integer tq_len [0:255];
    integer tq_head [0:1]; integer tq_tail [0:1];
    initial begin tq_head[0] = 0; tq_head[1] = 0; tq_tail[0] = 0; tq_tail[1] = 0; end

    // the frame in hb (n bytes) into the transmit stream; user = tuser of the first word
    task host_send_hb(input integer n, input [2:0] user, input integer stall, input expect);
        integer i, e;
        begin
            if (expect) begin
                e = user[0] * 128 + (tq_tail[user[0]] % 128);
                for (i = 0; i < n; i = i + 1) tq_mem[e*2048 + i] = hb[i];
                tq_len[e] = n; tq_tail[user[0]] = tq_tail[user[0]] + 1;
            end
            for (i = 0; i < n; i = i + 4) begin
                @(negedge clk);
                // bytes behind the end of the frame carry rubbish on purpose
                s_tdata = {(i + 3 < n) ? hb[i+3] : 8'hA5, (i + 2 < n) ? hb[i+2] : 8'h5A,
                           (i + 1 < n) ? hb[i+1] : 8'hC3, hb[i]};
                s_tkeep = (n - i >= 4) ? 4'hF : (n - i == 3) ? 4'h7 : (n - i == 2) ? 4'h3 : 4'h1;
                s_tlast = (i + 4 >= n); s_tuser = (i == 0) ? user : ~user; s_tvalid = 1;
                @(posedge clk); while (!s_tready) @(posedge clk);
                if (stall > 0 && i == (n / 8) * 4) begin
                    @(negedge clk); s_tvalid = 0; repeat (stall) @(negedge clk);
                end
            end
            @(negedge clk); s_tvalid = 0; s_tlast = 0;
        end
    endtask

    // a frame with a pseudo-random payload on queue q
    task host_send_q(input integer n, input integer seed, input integer stall, input expect, input q);
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) hb[i] = (i == 0) ? 8'h0A : (i == 6) ? (8'hE0 | q) : pbyte(seed + 7777, i);
            host_send_hb(n, {2'b00, q}, stall, expect);
        end
    endtask
    task host_send(input integer n, input integer seed, input integer stall, input expect);
        begin
            host_send_q(n, seed, stall, expect, 1'b0);
        end
    endtask

    // an IPv4 frame with empty checksum fields and the request to fill them in; the expected
    // frame carries the checksums worked out here
    task host_send_ip(input vlan, input [7:0] proto, input integer plen, input integer seed, input q);
        integer n, i, e;
        begin
            build_ip(1'b1, MAC2, 8'hE0 | q, vlan, proto, plen, seed, 1'b1, n);
            e = q * 128 + (tq_tail[q] % 128);
            for (i = 0; i < n; i = i + 1) tq_mem[e*2048 + i] = hb[i];
            tq_len[e] = n; tq_tail[q] = tq_tail[q] + 1;
            build_ip(1'b1, MAC2, 8'hE0 | q, vlan, proto, plen, seed, 1'b0, n);
            host_send_hb(n, {2'b10, q}, 0, 0);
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
    reg probe = 0; integer probe_ok = 0;   // a frame on no list is counted instead of reported
    integer frag_len = 0;                  // bytes of the last fragment, preamble included
    reg gap_check = 1;
    time tx_start_time = 0, tx_end_time = 0, tx_sfd_time = 0;
    integer k; reg [31:0] mc; integer dl, el, me; reg is_pause; reg [47:0] m_da, m_sa; reg mq;
    reg [0:0] ord [0:1023]; integer ord_n = 0;         // queue of every frame seen, in order

    // time-aware shaper check: every frame, with its gap, inside a window of its queue
    reg         qbv_check = 0;
    reg  [63:0] ptp_k = 0;                 // PTP time = ptp_k + $time, in ns
    integer     qbv_cycle = 500000, qbv_split = 400000, qbv_frames0 = 0, qbv_frames1 = 0;
    reg  [63:0] ph; integer ws, we, dur;

    task mon_end;
        begin
            mc = 32'hFFFFFFFF; dl = mn - 8;
            for (k = 8; k < mn; k = k + 1) mc = crc_byte(mc, mb[k]);
            if (mon_er) er_seen = er_seen + 1;
            if (mn < 8 || mc !== 32'hDEBB20E3 || mon_er) begin
                frag_seen = frag_seen + 1; frag_len = mn;
                if (!expect_frag) fail("transmit: bad frame on the line (CRC, TX_ER or too short)");
            end else begin
                for (k = 0; k < 7; k = k + 1) if (mb[k] !== 8'h55) fail("transmit: preamble");
                if (mb[7] !== 8'hD5) fail("transmit: SFD");
                if (dl < 64) fail("transmit: frame shorter than 64 bytes");
                m_da = {mb[8], mb[9], mb[10], mb[11], mb[12], mb[13]};
                m_sa = {mb[14], mb[15], mb[16], mb[17], mb[18], mb[19]};
                is_pause = (m_da == PAUSE_DA) && mb[20] == 8'h88 && mb[21] == 8'h08;
                // frames too short to carry the queue tag: the queue that expects such a frame
                if ((mb[14] & 8'hFE) === 8'hE0) mq = mb[14][0];
                else mq = !(tq_head[0] != tq_tail[0] && tq_len[tq_head[0] % 128] <= 6);
                if (is_pause) begin
                    pause_seen = pause_seen + 1; last_quanta = {mb[24], mb[25]};
                    if (m_sa !== MAC0 || mb[22] !== 8'h00 || mb[23] !== 8'h01 || dl != 64)
                        fail("transmit: malformed PAUSE frame");
                end else if (tq_head[mq] == tq_tail[mq]) begin
                    if (probe) probe_ok = probe_ok + 1;
                    else fail("transmit: frame on the line that was not expected");
                end
                else begin
                    me = mq * 128 + (tq_head[mq] % 128);
                    el = tq_len[me];
                    if (dl != ((el < 60) ? 60 : el) + 4) begin
                        fail("transmit: length mismatch");
                        if (errors <= 30) $display("   got %0d, expected %0d (+pad+FCS)", dl, el);
                    end else
                        for (k = 0; k < dl - 4; k = k + 1)
                            if (mb[8+k] !== ((k < el) ? tq_mem[me*2048 + k] : 8'h00)) begin
                                fail("transmit: data mismatch");
                                if (errors <= 30) $display("   queue %0d byte %0d: got %h, expected %h", mq, k,
                                                           mb[8+k], (k < el) ? tq_mem[me*2048 + k] : 8'h00);
                                k = dl;
                            end
                    tq_head[mq] = tq_head[mq] + 1; tx_seen = tx_seen + 1;
                    if (ord_n < 1024) ord[ord_n] = mq;
                    ord_n = ord_n + 1;
                    if (qbv_check) begin
                        ph  = (ptp_k + tx_start_time) % qbv_cycle;
                        dur = tx_end_time - tx_start_time + (gmii_mode ? 96 : 960);
                        ws  = mq ? qbv_split : 0; we = mq ? qbv_cycle : qbv_split;
                        if (ph < ws || ph + dur > we) begin
                            fail("time-aware shaper: frame outside the window of its queue");
                            if (errors <= 30) $display("   queue %0d: phase %0d ns, %0d ns long, window %0d..%0d", mq, ph, dur, ws, we);
                        end
                        if (mq) qbv_frames1 = qbv_frames1 + 1; else qbv_frames0 = qbv_frames0 + 1;
                    end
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
                if (mn == 8) tx_sfd_time = $time;
            end else if (!nib) begin lo = txd[3:0]; nib = 1; end
            else begin
                if (mn < 2048) mb[mn] = {txd[3:0], lo}; mn = mn + 1; nib = 0;
                if (mn == 8) tx_sfd_time = $time;
            end
            idle = 0;
        end else begin
            if (in_frame) begin in_frame = 0; tx_end_time = $time; mon_end; end
            if (idle < 100000) idle = idle + 1;
        end
    end

    // low power idle on the transmit pins: TX_EN low, TX_ER high, TXD = 01
    reg lpi_now = 0; integer lpi_entries = 0; time lpi_end_time = 0;
    always @(posedge mon_clk) begin
        if (!tx_en && tx_er) begin
            if ((gmii_mode ? txd : {4'h0, txd[3:0]}) !== 8'h01) fail("transmit: TX_ER outside a frame without the LPI code");
            if (!lpi_now) lpi_entries = lpi_entries + 1;
            lpi_now = 1;
        end else begin
            if (lpi_now) lpi_end_time = $time;
            lpi_now = 0;
        end
    end

    // forced collisions (half duplex): col_left collisions, each col_at byte times into a frame
    // (plus col_half clocks: a byte takes two clocks on MII)
    integer col_left = 0, col_at = 20, col_half = 0, cb;
    always @(posedge tclk) if (col_left > 0 && tx_en && !col) begin
        cb = 0;
        while (cb < 2 * col_at + col_half && tx_en) begin @(posedge tclk); cb = cb + 1; end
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
            while ((tq_head[0] != tq_tail[0] || tq_head[1] != tq_tail[1] || in_frame) && n < 4000000) begin
                @(posedge clk); n = n + 1;
            end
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

    // ------------------------------------------------------------------ PTP helpers
    // read the PTP clock: returns seconds * 1e9 + ns, and calibrates ptp_k against $time
    task ptp_capture(output [63:0] total);
        reg [31:0] s, n; time e;
        begin
            reg_wr(8'h6C, 8'h01); e = wr_edge;
            reg_rd32(8'h60, s); reg_rd32(8'h64, n);
            total = s * 64'd1000000000 + n;
            ptp_k = total - e;          // value of the clock during the cycle that starts at e
        end
    endtask
    task ptp_set(input [31:0] s, input [31:0] n);
        begin
            reg_wr32(8'h60, s); reg_wr32(8'h64, n); reg_wr(8'h6C, 8'h02);
        end
    endtask
    task ptp_read_ts(input [7:0] base, output [63:0] total);
        reg [31:0] s, n;
        begin
            reg_rd32(base, s); reg_rd32(base + 8'd4, n);
            total = s * 64'd1000000000 + n;
        end
    endtask

    // a PTP message over Ethernet: msg = message type, seq = sequence number
    task phy_ptp(input [47:0] da, input [3:0] msg, input [15:0] seq, input expect);
        integer i;
        begin
            for (i = 0; i < 60; i = i + 1) fb[i] = rxbyte(da, 16'h88F7, 900 + seq, i);
            fb[14] = {4'h1, msg}; fb[15] = 8'h02; fb[44] = seq[15:8]; fb[45] = seq[7:0];
            phy_send(64, 0, expect);
        end
    endtask

    // ------------------------------------------------------------------ tests
    reg [7:0] d8; reg [15:0] d16; reg [31:0] c0; integer i, j, n0, s0; time t0, t1;
    integer n_jam, n_miss, w;
    reg [63:0] p0, p1, p2; reg signed [63:0] dd, dd2;

    task test_tx(input integer base);
        begin
            host_send(1, base + 1, 0, 1);    host_send(45, base + 2, 0, 1);  host_send(59, base + 3, 0, 1);
            host_send(60, base + 4, 0, 1);   host_send(61, base + 5, 0, 1);  host_send(64, base + 6, 0, 1);
            host_send(333, base + 7, 0, 1);  host_send(1514, base + 8, 0, 1); host_send(62, base + 9, 0, 1);
            host_send(1518, base + 10, 0, 1); host_send(63, base + 11, 3, 1); host_send(2, base + 12, 0, 1);
            x_tx_ok = x_tx_ok + 12;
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
            // VLAN: a tagged frame may be four bytes longer
            phy_frame(MAC0, 16'h8100, 1522, base + 14, 0, 1);  x_rx_ok = x_rx_ok + 1;
            phy_frame(MAC0, 16'h8100, 1523, base + 15, 0, 0);  x_rx_len = x_rx_len + 1;
            phy_frame(MAC0, 16'h8100, 64, base + 16, 0, 1);    x_rx_ok = x_rx_ok + 1;
            wait_rx_idle;
            if (!last_user[2]) fail("VLAN flag missing on a tagged frame");
        end
    endtask

    // checksum offload in both directions
    task test_checksum(input integer base);
        integer n;
        begin
            // transmit: the MAC fills in the IPv4 header checksum and the UDP/TCP checksum
            host_send_ip(1'b0, 8'd17, 18, base + 1, 1'b0);   host_send_ip(1'b0, 8'd17, 33, base + 2, 1'b0);
            host_send_ip(1'b0, 8'd6, 0, base + 3, 1'b0);     host_send_ip(1'b0, 8'd6, 257, base + 4, 1'b0);
            host_send_ip(1'b1, 8'd17, 100, base + 5, 1'b0);  host_send_ip(1'b1, 8'd6, 1001, base + 6, 1'b0);
            host_send_ip(1'b0, 8'd17, 1, base + 7, 1'b1);    host_send_ip(1'b0, 8'd17, 1472, base + 8, 1'b0);
            host_send_ip(1'b0, 8'd17, 0, base + 9, 1'b0);    host_send_ip(1'b0, 8'd6, 2, base + 10, 1'b0);
            x_tx_ok = x_tx_ok + 10;
            // a frame that is not IPv4 goes out unchanged, with or without the request
            host_send_q(100, base + 11, 0, 1, 1'b0);
            for (i = 0; i < 90; i = i + 1) hb[i] = (i == 6) ? 8'hE0 : pbyte(base + 12, i) | 8'h80;
            host_send_hb(90, 3'b100, 0, 1);
            x_tx_ok = x_tx_ok + 2;
            wait_tx_idle;

            // receive: good checksums
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 18, base + 20, 1'b1, n);  phy_send(n + 4, 0, 1);
            if (calc_user(n) !== 8'b1111_0000) fail("test bench: reference flags of a good UDP frame");
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 301, base + 21, 1'b1, n); phy_send(n + 4, 0, 1);
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd6, 0, base + 22, 1'b1, n);    phy_send(fl(n) + 4, 0, 1);
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd6, 777, base + 23, 1'b1, n);  phy_send(n + 4, 0, 1);
            build_ip(1'b0, MAC0, 8'h02, 1'b1, 8'd17, 55, base + 24, 1'b1, n);  phy_send(n + 4, 0, 1);
            if (calc_user(n) !== 8'b1111_0100) fail("test bench: reference flags of a tagged UDP frame");
            build_ip(1'b0, BCAST, 8'h02, 1'b1, 8'd6, 1400, base + 25, 1'b1, n); phy_send(n + 4, 0, 1);
            // a short packet, padded to the minimum frame: the padding is not part of the sum
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 3, base + 26, 1'b1, n);
            for (i = n; i < 60; i = i + 1) fb[i] = 8'hEE;
            phy_send(64, 0, 1);
            if (calc_user(60) !== 8'b1111_0000) fail("test bench: reference flags of a padded UDP frame");
            x_rx_ok = x_rx_ok + 7;
            // wrong checksums: the frame is still delivered, the flags tell
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 64, base + 27, 1'b1, n);
            fb[50] = fb[50] ^ 8'h01;                         // payload byte: UDP checksum wrong
            phy_send(n + 4, 0, 1);
            if (calc_user(n) !== 8'b0111_0000) fail("test bench: reference flags, bad UDP checksum");
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd6, 64, base + 28, 1'b1, n);
            fb[22] = fb[22] ^ 8'h10;                         // TTL: header checksum wrong, TCP sum still right
            phy_send(n + 4, 0, 1);
            if (calc_user(n) !== 8'b1101_0000) fail("test bench: reference flags, bad header checksum");
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd6, 64, base + 29, 1'b1, n);
            fb[n-1] = fb[n-1] ^ 8'h80;                       // last byte of the segment
            phy_send(n + 4, 0, 1);
            // UDP without a checksum, a fragment, another protocol, a truncated packet
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 40, base + 30, 1'b0, n);
            fb[24] = 8'h00; fb[25] = 8'h00;
            phy_send(n + 4, 0, 1);
            if (calc_user(n) !== 8'b0001_0000) fail("test bench: reference flags, UDP without checksum");
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 40, base + 31, 1'b1, n);
            fb[20] = 8'h20;                                  // more fragments
            phy_send(n + 4, 0, 1);
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd1, 40, base + 32, 1'b1, n);
            phy_send(n + 4, 0, 1);
            build_ip(1'b0, MAC0, 8'h02, 1'b0, 8'd17, 200, base + 33, 1'b1, n);
            phy_send(n + 4 - 60, 0, 1);                      // the frame ends before the packet does
            if (calc_user(n - 60) !== 8'b0011_0000) fail("test bench: reference flags, truncated packet");
            x_rx_ok = x_rx_ok + 7;
            wait_rx_idle;
        end
    endtask

    initial begin
        // the CRC function against the published check value
        c0 = 32'hFFFFFFFF;
        for (i = 0; i < 9; i = i + 1) c0 = crc_byte(c0, 8'h31 + i);
        if (~c0 !== 32'hCBF43926) fail("test bench CRC function is wrong");
        // the checksum fold against the example of RFC 1071 (0001 f203 f4f5 f6f7 -> ddf2)
        if (fold(32'h0001 + 32'hF203 + 32'hF4F5 + 32'hF6F7) !== 16'hDDF2) fail("test bench checksum function is wrong");

        repeat (8) @(posedge clk); rst_n = 1; repeat (20) @(posedge clk);

        reg_rd(8'h7F, d8); if (d8 !== 8'h30) fail("version register");
        set_mac(8'h00, MAC0);
        reg_rd(8'h03, d8); if (d8 !== 8'hCC) fail("address register read back");
        reg_wr(8'h06, 8'h03);                     // TX and RX on, MII, full duplex

`ifndef SHORT
        // ---- 1. MII transmit: lengths around the padding limit, maximum length
        $display("[%0t] MII transmit", $time);
        rdy_mode = 2;
        test_tx(100);

        // ---- 2. oversize frames are dropped (1518 bytes normal, 500 bytes express)
        host_send(1519, 120, 0, 0);        x_tx_drop = x_tx_drop + 1;
        host_send(70, 121, 0, 1);          x_tx_ok = x_tx_ok + 1;
        host_send_q(501, 122, 0, 0, 1'b1); x_tx_drop = x_tx_drop + 1;
        host_send_q(500, 123, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1;
        host_send_q(1, 124, 0, 1, 1'b1);   x_tx_ok = x_tx_ok + 1;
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
                for (i = 0; i < 5; i = i + 1) host_send(400 + i, 140 + i, 0, 1);
                x_tx_ok = x_tx_ok + 5;
            end
            begin
                repeat (60000) @(posedge clk);
                if (s_tready) fail("transmit buffer did not fill up");
                reg_rd(8'h14, d8); if (d8 < 8'd90) fail("transmit level register");
                if (tx_seen != n0 + 1) fail("transmitted while TX was disabled");
                reg_wr(8'h06, 8'h03);
            end
        join
        wait_tx_idle;

        // ---- 5. two queues: the express queue goes first
        $display("[%0t] transmit queues", $time);
        reg_wr(8'h06, 8'h02);
        n0 = ord_n;
        host_send_q(100, 150, 0, 1, 1'b0); host_send_q(101, 151, 0, 1, 1'b0); host_send_q(102, 152, 0, 1, 1'b0);
        host_send_q(103, 153, 0, 1, 1'b1); host_send_q(104, 154, 0, 1, 1'b1);
        x_tx_ok = x_tx_ok + 5;
        repeat (200) @(posedge clk);
        reg_wr(8'h06, 8'h03);
        wait_tx_idle;
        // the first normal frame was already on its way to the MAC; then express before normal
        if (ord[n0] !== 1'b0 || ord[n0+1] !== 1'b1 || ord[n0+2] !== 1'b1 || ord[n0+3] !== 1'b0 || ord[n0+4] !== 1'b0)
            fail("express queue was not served first");

        // ---- 6. MII receive: good frames, bad frames, VLAN, statistics
        $display("[%0t] MII receive", $time);
        test_rx(200);

        // ---- 7. address filter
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

        // ---- 8. interrupt
        reg_wr(8'h08, 8'hFF); reg_wr(8'h09, 8'h01);
        repeat (4) @(posedge clk); if (irq) fail("irq high after clearing");
        phy_frame(MAC0, 16'h0800, 64, 320, 0, 1); x_rx_ok = x_rx_ok + 1;
        wait_rx_idle;
        if (!irq) fail("no interrupt for a received frame");
        reg_rd(8'h08, d8); if (!d8[0]) fail("irq status bit 0");
        reg_wr(8'h08, 8'h01); repeat (4) @(posedge clk); if (irq) fail("irq not cleared");
        reg_wr(8'h09, 8'h00);

        // ---- 9. PAUSE received: transmission waits for the pause time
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

        // ---- 10. PAUSE sent: the receive buffer passes the high watermark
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

        // ---- 11. receive buffer overflow: the frame that does not fit is dropped whole
        rdy_mode = 0;
        phy_frame(MAC0, 16'h0800, 1518, 420, 0, 1); x_rx_ok = x_rx_ok + 1;
        phy_frame(MAC0, 16'h0800, 1000, 421, 0, 0); x_rx_drop = x_rx_drop + 1;
        phy_frame(MAC0, 16'h0800, 300, 422, 0, 1);  x_rx_ok = x_rx_ok + 1;
        reg_rd(8'h13, d8); if (d8 < 8'd110) fail("receive level register");
        rdy_mode = 2;
        wait_rx_idle;
        phy_frame(MAC0, 16'h0800, 64, 423, 0, 1);   x_rx_ok = x_rx_ok + 1;
        wait_rx_idle;

        // ---- 11b. transmit queue 0 filled to the last word. A 60-byte frame takes 16 words
        // with its header, and 24 of them are exactly the 384 words of the queue: with the
        // transmitter off, the 25th must wait instead of overwriting the first.
        $display("[%0t] buffer filled exactly", $time);
        reg_wr(8'h06, 8'h02);
        fork
            for (i = 0; i < 25; i = i + 1) begin host_send(60, 1430 + i, 0, 1); x_tx_ok = x_tx_ok + 1; end
            begin repeat (3000) @(posedge clk); reg_wr(8'h06, 8'h03); end
        join
        wait_tx_idle;

        // ---- 11c. receive buffer filled to the last word: 32 frames of 16 words with the
        // host not reading, and two more that must be dropped whole. This also shows that
        // every word of the frames received so far was given back.
        rdy_mode = 0;
        for (i = 0; i < 32; i = i + 1) begin phy_frame(MAC0, 16'h0800, 64, 1460 + i, 0, 1); x_rx_ok = x_rx_ok + 1; end
        for (i = 0; i < 2; i = i + 1) begin phy_frame(MAC0, 16'h0800, 64, 1495 + i, 0, 0); x_rx_drop = x_rx_drop + 1; end
        rdy_mode = 2;
        wait_rx_idle;

        // ---- 12. both directions at once, both queues
        $display("[%0t] both directions", $time);
        fork
            for (i = 0; i < 12; i = i + 1) begin host_send_q(64 + 37 * i, 500 + i, 0, 1, i[0]); x_tx_ok = x_tx_ok + 1; end
            for (j = 0; j < 12; j = j + 1) begin phy_frame(MAC0, 16'h0800, 64 + 41 * j, 520 + j, 0, 1); x_rx_ok = x_rx_ok + 1; end
        join
        wait_tx_idle; wait_rx_idle;
        check_all_counters;

        // ---- 13. checksum offload
        $display("[%0t] checksum offload", $time);
        test_checksum(1000);

        // ---- 14. PTP clock and timestamps
        $display("[%0t] PTP", $time);
        // the clock runs at 20 ns per host clock cycle from reset on
        ptp_capture(p1); t0 = wr_edge;
        repeat (777) @(posedge clk);
        ptp_capture(p2);
        if (p2 - p1 != wr_edge - t0) fail("PTP clock does not advance by 20 ns per cycle");
        // set, and the roll-over into the next second
        ptp_set(32'd5, 32'd999_990_000); t0 = wr_edge;
        ptp_capture(p0); t1 = wr_edge;
        if (p0 != 64'd5_999_990_000 + (t1 - t0) - 20) begin
            fail("PTP clock set"); $display("   read %0d", p0);
        end
        repeat (600) @(posedge clk);
        ptp_capture(p1);
        if (p1 / 64'd1000000000 != 64'd6) fail("PTP seconds did not roll over");
        if (p1 - p0 != wr_edge - t1) fail("PTP clock lost time at the roll-over");
        // pulse per second: high for the first 100 ms of a second
        if (!pps) fail("pps low at the start of a second");
        // rate trim: 20.5 ns per cycle
        reg_wr32(8'h68, 32'h14_800000);
        ptp_capture(p0); t0 = wr_edge;
        repeat (1000) @(posedge clk);
        ptp_capture(p1);
        dd = (p1 - p0) - ((wr_edge - t0) / 20) * 41 / 2;
        if (dd < -1 || dd > 1) begin fail("PTP addend"); $display("   off by %0d ns", dd); end
        reg_wr32(8'h68, 32'h14_000000);
        // the addend is taken as a whole with its top byte: the low bytes alone change nothing
        reg_wr(8'h68, 8'hFF); reg_wr(8'h69, 8'hFF); reg_wr(8'h6A, 8'hFF);
        ptp_capture(p0); t0 = wr_edge;
        repeat (1000) @(posedge clk);
        ptp_capture(p1);
        if (p1 - p0 != wr_edge - t0) fail("PTP addend took effect before its top byte was written");
        reg_wr32(8'h68, 32'h14_000000);
        ptp_capture(p0);

        // receive timestamp: a Sync message
        reg_wr(8'h6D, 8'h03); reg_wr(8'h16, 8'h03); reg_wr(8'h17, 8'h01);
        repeat (4) @(posedge clk); if (irq) fail("irq high before any timestamp");
        phy_ptp(PTP_DA, 4'h8, 16'h1111, 0);            // multicast not enabled: rejected, no stamp
        reg_wr(8'h06, 8'h0B);
        phy_ptp(PTP_DA, 4'hB, 16'h2222, 1); x_rx_ok = x_rx_ok + 1;   // Announce: not an event message
        wait_rx_idle;
        if (!last_user[3]) fail("PTP flag missing");
        reg_rd(8'h6D, d8); if (d8[0]) fail("timestamp kept for a message that is not an event");
        phy_ptp(PTP_DA, 4'h0, 16'hBEEF, 1); x_rx_ok = x_rx_ok + 1; t0 = rx_sfd_time;
        phy_ptp(PTP_DA, 4'h1, 16'h3333, 1); x_rx_ok = x_rx_ok + 1;   // the first stamp stays
        wait_rx_idle;
        if (!irq) fail("no interrupt for a timestamp");
        reg_rd(8'h6D, d8); if (!d8[0]) fail("receive timestamp not valid");
        reg_rd16(8'h78, d16); if (d16 !== 16'hBEEF) fail("receive timestamp: sequence number");
        reg_rd(8'h7A, d8); if (d8 !== 8'h00) fail("receive timestamp: message type");
        ptp_read_ts(8'h70, p1);
        dd = p1 - (ptp_k + t0);
        if (dd < 0 || dd > 250) begin fail("receive timestamp is not the time of the SFD"); $display("   off by %0d ns", dd); end
        reg_wr(8'h6D, 8'h01); reg_wr(8'h16, 8'h01);
        repeat (4) @(posedge clk); if (irq) fail("timestamp interrupt not cleared");
        phy_ptp(PTP_DA, 4'h2, 16'h4444, 1); x_rx_ok = x_rx_ok + 1; t0 = rx_sfd_time;
        wait_rx_idle;
        reg_rd16(8'h78, d16); if (d16 !== 16'h4444) fail("second receive timestamp: sequence number");
        ptp_read_ts(8'h70, p1);
        dd2 = p1 - (ptp_k + t0);
        if (dd2 < 0 || dd2 > 250 || dd2 - dd > 21 || dd - dd2 > 21) begin
            fail("receive timestamps jitter by more than one host clock"); $display("   %0d and %0d ns", dd, dd2);
        end
        reg_wr(8'h6D, 8'h01); reg_wr(8'h06, 8'h03);

        // transmit timestamp: only for the frame that asks for it
        host_send(100, 1100, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        reg_rd(8'h6D, d8); if (d8[1]) fail("transmit timestamp without a request");
        for (i = 0; i < 80; i = i + 1) hb[i] = (i == 6) ? 8'hE1 : pbyte(1101, i);
        host_send_hb(80, 3'b011, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        t0 = tx_sfd_time;
        reg_rd(8'h6D, d8); if (!d8[1]) fail("transmit timestamp not valid");
        ptp_read_ts(8'h80, p1);
        dd = p1 - (ptp_k + t0);
        if (dd < -100 || dd > 250) begin fail("transmit timestamp is not the time of the SFD"); $display("   off by %0d ns", dd); end
        reg_wr(8'h6D, 8'h02); reg_wr(8'h16, 8'h03); reg_wr(8'h17, 8'h00);

        // ---- 15. time-aware shaper: 400 us for the normal queue, 100 us for the express queue
        $display("[%0t] time-aware shaper", $time);
        reg_wr32(8'hA0, {24'd400000, 8'h01}); reg_wr32(8'hA4, {24'd100000, 8'h02});
        reg_wr(8'h91, 8'h01);
        reg_rd(8'hA5, d8); if (d8 !== 8'hA0) fail("gate list read back");     // 100000 = 0186A0h
        // the list starts at the next full second of the PTP clock; until then all gates are open
        ptp_set(32'd10, 32'd999_800_000);
        reg_wr(8'h90, 8'h01);
        n0 = tx_seen;
        host_send_q(64, 1190, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1;
        repeat (5000) @(posedge clk);                        // 100 us: still before the second
        if (tx_seen != n0 + 1) fail("shaper held a frame back before its list started");
        repeat (10000) @(posedge clk);
        ptp_capture(p0);
        if (p0 / 64'd1000000000 != 64'd11) fail("test bench: the PTP second has not passed");
        qbv_check = 1;
        // five 1000-byte frames (81 us each) do not fit into one 400 us window; the express
        // frames wait for their own window although they have priority
        for (i = 0; i < 3; i = i + 1) begin host_send_q(1000, 1200 + i, 0, 1, 1'b0); x_tx_ok = x_tx_ok + 1; end
        for (i = 0; i < 4; i = i + 1) begin host_send_q(300 + i, 1210 + i, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1; end
        for (i = 0; i < 9; i = i + 1) begin host_send_q(1000 - 90 * i, 1220 + i, 0, 1, 1'b0); x_tx_ok = x_tx_ok + 1; end
        for (i = 0; i < 6; i = i + 1) begin host_send_q(60 + 80 * i, 1230 + i, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1; end
        wait_tx_idle;
        if (qbv_frames0 != 12 || qbv_frames1 != 10) fail("time-aware shaper: frame count");
        // a gate that never opens holds its queue back completely
        reg_wr32(8'hA4, {24'd100000, 8'h00});
        n0 = tx_seen;
        host_send_q(64, 1240, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1;
        host_send_q(64, 1241, 0, 1, 1'b0); x_tx_ok = x_tx_ok + 1;
        repeat (100000) @(posedge clk);                      // 2 ms = 4 cycles
        if (tx_seen != n0 + 1 || tq_head[1] == tq_tail[1]) fail("a closed gate let a frame through");
        qbv_check = 0;
        // both gates closed and one frame waiting in each queue: when both gates open in the
        // same list entry, the express frame has to go first
        reg_wr(8'hA0, 8'h00);
        host_send_q(64, 1242, 0, 1, 1'b0); x_tx_ok = x_tx_ok + 1;
        repeat (30000) @(posedge clk);                       // 600 us, more than one cycle
        if (tq_head[0] == tq_tail[0] || tq_head[1] == tq_tail[1]) fail("closed gates let a frame through");
        n0 = ord_n;
        reg_wr(8'hA0, 8'h03);
        wait_tx_idle;
        if (ord_n != n0 + 2 || ord[n0] !== 1'b1 || ord[n0+1] !== 1'b0)
            fail("both gates open: the express frame was not sent first");
        reg_wr(8'h90, 8'h00);                                // shaper off: all gates open
        wait_tx_idle;

        // ---- 16. Energy Efficient Ethernet
        $display("[%0t] low power idle", $time);
        if (lpi_entries != 0) fail("low power idle signalled while it was disabled");
        reg_wr(8'h39, 8'd2); reg_wr(8'h3A, 8'd24); reg_wr(8'h38, 8'h01);
        repeat (2000) @(posedge clk);                        // 40 us: idle time is 2 x 64 byte times = 10 us
        if (!lpi_now) fail("transmitter did not enter low power idle");
        reg_rd(8'h38, d8); if (d8 !== 8'h11) fail("EEE status register");
        host_send(64, 1300, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        // wake time 24 x 16 byte times = 30.7 us of normal idle before the frame
        if (tx_start_time - lpi_end_time < 30720) fail("frame sent before the wake time was over");
        if (tx_start_time - lpi_end_time > 36000) fail("wake took too long");
        repeat (2000) @(posedge clk);
        if (!lpi_now || lpi_entries != 2) fail("transmitter did not go back to low power idle");
        reg_wr(8'h38, 8'h00);
        repeat (200) @(posedge clk);
        if (lpi_now) fail("low power idle not left when EEE was switched off");
        // the link partner signals low power idle
        reg_wr(8'h16, 8'h03);
        phy_lpi(500);
        reg_rd(8'h16, d8); if (!d8[1]) fail("receive LPI change not flagged");
        @(negedge rclk); rx_er = 1; rxd = 8'h01; repeat (20) @(negedge rclk);
        reg_rd(8'h38, d8); if (!d8[5]) fail("receive LPI status");
        rx_er = 0; rxd = 0; repeat (40) @(negedge rclk);
        phy_frame(MAC0, 16'h0800, 64, 1310, 0, 1); x_rx_ok = x_rx_ok + 1;
        wait_rx_idle;
        check_all_counters;

        // ---- 17. half duplex: deferral, collision and retry, late collision, 16 attempts
        $display("[%0t] half duplex", $time);
        reg_wr(8'h06, 8'h00); half_mode = 1; reg_wr(8'h06, 8'h23);
        crs_force = 1; n0 = tx_seen;
        host_send(64, 600, 0, 1); x_tx_ok = x_tx_ok + 1;
        repeat (3000) @(posedge clk);
        if (tx_en || tx_seen != n0) fail("transmitted while the carrier was busy");
        crs_force = 0; t0 = $time;
        wait_tx_idle;
        if (tx_start_time - t0 < 960) fail("no inter-frame gap after the carrier went away");
        expect_frag = 1; s0 = frag_seen;
        col_at = 20; col_left = 3;                       // three collisions, then success
        host_send(100, 601, 0, 1); x_tx_ok = x_tx_ok + 1; x_tx_col = x_tx_col + 3;
        wait_tx_idle;
        if (col_left != 0 || frag_seen != s0 + 3) fail("collision retry");
        col_at = 3; col_left = 1;                        // collision inside the preamble
        host_send_q(100, 602, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1; x_tx_col = x_tx_col + 1;
        wait_tx_idle;
        col_at = 90; col_left = 1;                       // late collision: dropped, not retried
        n0 = tx_seen;
        host_send(200, 603, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 1;
        host_send(64, 604, 0, 1);  x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_seen != n0 + 1) fail("late collision");
        // one slot time is 64 bytes from the start of the preamble: a collision just before
        // it is retried, one just after it is fatal
        col_at = 58; col_left = 1; n0 = tx_seen;
        host_send(100, 609, 0, 1); x_tx_ok = x_tx_ok + 1; x_tx_col = x_tx_col + 1;
        wait_tx_idle;
        if (col_left != 0 || tx_seen != n0 + 1) fail("collision before the end of the slot time not retried");
        col_at = 66; col_left = 1; n0 = tx_seen;
        host_send(100, 610, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 1;
        host_send(64, 611, 0, 1);  x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (col_left != 0 || tx_seen != n0 + 1) fail("collision after the slot time retried");
        // a collision in the FCS (76 bytes on the line with the preamble): the frame counts
        // as lost, like any late collision
        col_at = 73; col_left = 1; n0 = tx_seen;
        host_send(64, 607, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 1;
        host_send(64, 608, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (col_left != 0 || tx_seen != n0 + 1) fail("collision at the end of a frame");
        // The end of a frame, clock by clock. COL rises i clocks after byte 72 (the frame has
        // 76 bytes with the preamble). Up to some i the MAC still sees the collision: the frame
        // is lost and the jam follows without TX_EN going low (a jam behind an idle clock
        // would be a frame without a gap for the monitor), 32 bits long. After that the pins
        // are idle before the MAC knows: the frame went out complete and counts as sent. Both
        // must happen, in this order, and the counters must agree with the line.
        n_jam = 0; n_miss = 0; probe = 1;
        for (i = 0; i < 12; i = i + 1) begin
            col_at = 72; col_half = i; col_left = 1; s0 = frag_seen; probe_ok = 0;
            host_send(64, 620 + i, 0, 0);
            w = 0;
            while (frag_seen == s0 && probe_ok == 0 && w < 400000) begin @(posedge clk); w = w + 1; end
            repeat (400) @(posedge clk);
            if (frag_seen + probe_ok != s0 + 1) fail("collision at the end of a frame: neither sent nor jammed");
            else if (probe_ok) begin
                n_miss = n_miss + 1; x_tx_ok = x_tx_ok + 1;
            end else begin
                n_jam = n_jam + 1; x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 1;
                if (n_miss != 0) fail("collision at the end of a frame: seen after a later one was not");
                // complete frame or a cut FCS, then four jam bytes
                if (frag_len < 77 || frag_len > 80) begin
                    fail("collision at the end of a frame: jam is not 32 bits"); $display("   %0d bytes", frag_len);
                end
            end
            col_left = 0; col = 0;
        end
        probe = 0; col_half = 0;
        $display("   end of a frame: %0d collisions jammed, %0d too late to be seen", n_jam, n_miss);
        // COL passes a two-flop synchronizer and the pins need one more clock: a collision that
        // rises three clocks or more before the last nibble ends (i = 0 to 5) must be jammed
        if (n_jam != 6 || n_miss != 6 || frag_len != 80) begin
            fail("collision at the end of a frame: not jammed up to three clocks before the end");
            $display("   %0d jammed, %0d complete, last fragment %0d bytes", n_jam, n_miss, frag_len);
        end
        wait_tx_idle;
        col_at = 30; col_left = 16;                      // 16 collisions: given up
        n0 = tx_seen; max_idle = 0;
        host_send(64, 605, 0, 0); x_tx_drop = x_tx_drop + 1; x_tx_col = x_tx_col + 16;
        // all 16 collisions must hit this frame: the next one is not queued before that
        w = 0;
        while (col_left != 0 && w < 2000000) begin @(posedge clk); w = w + 1; end
        if (col_left != 0) fail("gave up before the 16th attempt");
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

`else
        // SHORT: only the gigabit traffic and the bus tests below. This is the run with the
        // delays of the layout annotated (scripts/sdf_sim.sh), which is too slow for all of it.
        rdy_mode = 2;
`endif
        // ---- 18. gigabit: GMII, 125 MHz
        $display("[%0t] GMII", $time);
        repeat (20) @(posedge clk);
        gap_check = 0; first_gap_check = 1; rhalf = 4.001; gmii_mode = 1;
        reg_wr(8'h06, 8'h40); repeat (20) @(posedge clk); reg_wr(8'h06, 8'h43);
        gap_check = 1;
        test_tx(700);
        // the 32-bit stream at 50 MHz carries 1.6 Gbit/s: back-to-back reception at the
        // minimum gap, without flow control
        rdy_mode = 1; ifg_bytes = 12;
        test_rx(720);
        for (j = 0; j < 24; j = j + 1) begin phy_frame(MAC0, 16'h0800, 64 + 63 * j, 730 + j, 0, 1); x_rx_ok = x_rx_ok + 1; end
        wait_rx_idle;
        fork
            for (i = 0; i < 20; i = i + 1) begin host_send_q(60 + 23 * i, 740 + i, 0, 1, i[1]); x_tx_ok = x_tx_ok + 1; end
            for (j = 0; j < 20; j = j + 1) begin phy_frame(MAC0, 16'h0800, 64 + 67 * j, 770 + j, 0, 1); x_rx_ok = x_rx_ok + 1; end
        join
        wait_tx_idle; wait_rx_idle;
        test_checksum(2000);
`ifndef SHORT
        // flow control at gigabit speed
        reg_wr(8'h07, 8'h01);
        phy_pause(PAUSE_DA, 16'd100, 0); x_rx_pause = x_rx_pause + 1;
        t0 = $time;
        host_send(64, 800, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_start_time - t0 < 49000 || tx_start_time - t0 > 56000) fail("gigabit pause time");
        // 300 quanta: the pause timer borrows from its high byte on the way down
        phy_pause(PAUSE_DA, 16'd300, 0); x_rx_pause = x_rx_pause + 1;
        t0 = $time;
        host_send(64, 801, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        if (tx_start_time - t0 < 151400 || tx_start_time - t0 > 158400) begin
            fail("gigabit pause time of 300 quanta"); $display("   %0d ns", tx_start_time - t0);
        end
        // 70 short frames wait in the buffer at once (its frame counter once had six bits):
        // the transmitter is held by a PAUSE, then released
        phy_pause(PAUSE_DA, 16'd4000, 0); x_rx_pause = x_rx_pause + 1;
        n0 = tx_seen;
        for (i = 0; i < 70; i = i + 1) begin host_send(16, 1600 + i, 0, 1); x_tx_ok = x_tx_ok + 1; end
        repeat (200) @(posedge clk);
        if (tx_seen != n0) fail("transmitted during a pause");
        phy_pause(MAC0, 16'd0, 0); x_rx_pause = x_rx_pause + 1;
        wait_tx_idle;
        if (tx_seen != n0 + 70) fail("70 short frames queued at once");
        reg_wr(8'h07, 8'h00);
        // timestamps at gigabit speed
        ptp_capture(p0);
        reg_wr(8'h06, 8'h4B);
        phy_ptp(PTP_DA, 4'h3, 16'h5555, 1); x_rx_ok = x_rx_ok + 1; t0 = rx_sfd_time;
        wait_rx_idle;
        reg_rd16(8'h78, d16); if (d16 !== 16'h5555) fail("gigabit receive timestamp: sequence number");
        ptp_read_ts(8'h70, p1);
        dd = p1 - (ptp_k + t0);
        if (dd < 0 || dd > 120) begin fail("gigabit receive timestamp"); $display("   off by %0d ns", dd); end
        for (i = 0; i < 80; i = i + 1) hb[i] = (i == 6) ? 8'hE0 : pbyte(1102, i);
        host_send_hb(80, 3'b010, 0, 1); x_tx_ok = x_tx_ok + 1;
        wait_tx_idle;
        t0 = tx_sfd_time;
        reg_rd(8'h6D, d8); if (d8 !== 8'h03) fail("gigabit timestamps not valid");
        ptp_read_ts(8'h80, p1);
        dd = p1 - (ptp_k + t0);
        if (dd < -40 || dd > 120) begin fail("gigabit transmit timestamp"); $display("   off by %0d ns", dd); end
        // shaper at gigabit speed: 50 us / 50 us
        reg_wr32(8'hA0, {24'd50000, 8'h01}); reg_wr32(8'hA4, {24'd50000, 8'h02});
        qbv_cycle = 100000; qbv_split = 50000; qbv_frames0 = 0; qbv_frames1 = 0;
        ptp_set(32'd20, 32'd999_900_000);
        reg_wr(8'h90, 8'h01);
        repeat (10000) @(posedge clk);
        ptp_capture(p0);
        qbv_check = 1;
        for (i = 0; i < 16; i = i + 1) begin host_send_q(1500 - 31 * i, 1400 + i, 0, 1, 1'b0); x_tx_ok = x_tx_ok + 1; end
        for (i = 0; i < 16; i = i + 1) begin host_send_q(500 - 27 * i, 1420 + i, 0, 1, 1'b1); x_tx_ok = x_tx_ok + 1; end
        wait_tx_idle;
        if (qbv_frames0 != 16 || qbv_frames1 != 16) fail("gigabit shaper: frame count");
        qbv_check = 0; reg_wr(8'h90, 8'h00);

        // ---- 18b. the two bytes of a counter belong together, also when the bus addresses
        // another peripheral between the two reads (the sent-frames counter is above 255 now)
        for (i = 0; i < 70; i = i + 1) begin host_send(64, 1500 + i, 0, 1); x_tx_ok = x_tx_ok + 1; end
        wait_tx_idle;
        reg_rd(8'h40, d16[7:0]);
        @(negedge clk); paddr = 8'h48;                   // psel is low
        repeat (2) @(negedge clk);
        reg_rd(8'h41, d16[15:8]);
        if (d16 !== x_tx_ok[15:0] || x_tx_ok < 256) fail("counter read with other bus traffic in between");
`endif
        reg_wr(8'h06, 8'h40);
        check_all_counters;

        // ---- 19. MDIO read of PHY 5 register 2, then a write
        reg_wr(8'h08, 8'hFF);
        reg_wr(8'h0C, 8'd5); reg_wr(8'h0D, 8'd2); reg_wr(8'h10, 8'h01);
        reg_rd(8'h10, d8); if (d8[0] !== 1'b1) fail("MDIO busy not set");
        d8 = 1; while (d8[0]) reg_rd(8'h10, d8);
        reg_rd(8'h11, d16[7:0]); reg_rd(8'h12, d16[15:8]);
        if (d16 !== PHY_ID) begin fail("MDIO read data"); $display("  got %h", d16); end
        reg_wr(8'h0D, 8'd17); reg_wr(8'h0E, 8'h5A); reg_wr(8'h0F, 8'hA5); reg_wr(8'h10, 8'h02);
        d8 = 1; while (d8[0]) reg_rd(8'h10, d8);
        if (phy_wr_addr !== {5'd5, 5'd17} || phy_wr_data !== 16'hA55A) fail("MDIO write");
        reg_rd(8'h08, d8); if (!d8[5]) fail("MDIO interrupt status");

        // ---- 20. counters clear
        reg_wr(8'h07, 8'h04);
        reg_rd16(8'h48, d16); if (d16 !== 16'd0) fail("counter clear");

        $display("frames on the line: %0d sent, %0d PAUSE, %0d collision fragments; frames to the host: %0d",
                 tx_seen, pause_seen, frag_seen, rx_seen);
        $display("smallest gap between transmitted frames: %0d bit times (MII nibbles x4 / GMII bytes x8)", min_gap * 4);
`ifdef SDF_FILE
        $display("latest edge after the clk125 pin at gigabit speed: gmii_gtx_clk %0.2f ns, gmii_txd %0.2f ns", d_gtx, d_txd);
`endif
        if (errors == 0) $display("RESULT: PASS");
        else             $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    always #2_000_000 $fflush;          // keep the log file current

`ifdef SDF_FILE
    // cell and wire delays of the layout, from the sign-off timing analysis
    initial $sdf_annotate(`SDF_FILE, dut);
    always #20000 $fflush;              // this run takes hours: keep its log up to date
    // To show that the delays are in effect: the time from the rising edge at the clk125 pin
    // to the forwarded clock and to the last change of the transmit data, to be compared
    // with the arrival times in the timing report of the same corner.
    always @(posedge c125) t_c125 = $realtime;
    always @(posedge gtx_clk) if (gmii_mode && tx_en && $realtime - t_c125 > d_gtx) d_gtx = $realtime - t_c125;
    always @(txd) if (gmii_mode && tx_en && $realtime - t_c125 > d_txd) d_txd = $realtime - t_c125;
`endif

    initial begin
        #80_000_000;                    // the complete test takes 31 ms
        $display("RESULT: FAIL (watchdog, simulation hung)");
        $finish;
    end
endmodule
