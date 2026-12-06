// Receive path in the host clock domain: words and status from the MAC -> frame buffer
// (SRAM) -> AXI4-Stream (32 bit).
//
// The data words of a frame are written to the buffer as they arrive; the status word that
// follows decides: a good frame for this station is committed, everything else is thrown
// away and counted. The host therefore only ever sees complete, good frames, without FCS.
// The fill level drives the PAUSE request (xoff) with two watermarks.
//
// m_tuser is valid for the whole frame:
//   [0] broadcast   [1] multicast   [2] VLAN tagged   [3] PTP (EtherType 0x88F7)
//   [4] IPv4 header checksum checked  [5] ... and correct
//   [6] TCP/UDP checksum checked      [7] ... and correct
`default_nettype none
module rx_path (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [32:0] rf_rdata,     // from mac_rx: {0, data} or {1, status}
    input  wire        rf_empty,
    output wire        rf_re,

    output wire [31:0] m_tdata,      // first byte in [7:0]
    output wire [3:0]  m_tkeep,
    output wire        m_tlast,
    output wire        m_tvalid,
    input  wire        m_tready,
    output wire [7:0]  m_tuser,

    input  wire        fc_tx_en,
    input  wire [7:0]  wm_hi,        // watermarks in units of 8 bytes
    input  wire [7:0]  wm_lo,
    output reg         xoff,

    output wire        s0_en,
    output wire [8:0]  s0_addr,
    output wire [31:0] s0_din,
    output wire        s1_en,
    output wire [8:0]  s1_addr,
    input  wire [31:0] s1_dout,

    output wire [9:0]  level,
    output wire        ev_ok,        // one-cycle pulses for the statistics
    output wire        ev_crc,
    output wire        ev_len,
    output wire        ev_sym,
    output wire        ev_drop,
    output wire        ev_pause,
    output wire        ev_align,

    // for the timestamp unit
    output wire        fin,          // a frame has been accepted or dropped
    output wire        ptp_keep,     // with fin: accepted PTP event message
    output wire [15:0] ptp_seq,
    output wire [3:0]  ptp_msg
);
    // ---------------- MAC -> buffer ----------------
    reg         drop;                // a word of this frame did not fit
    wire        v      = ~rf_empty;
    wire        eof    = rf_rdata[32];
    wire [31:0] st     = rf_rdata[31:0];
    wire        fb_w_ready;
    wire        w_valid = v & ~eof & ~drop & fb_w_ready;
    wire        lost    = drop | st[15];
    wire        bad     = st[11] | st[12] | st[13] | st[14];
    assign      fin     = v & eof;
    wire        commit  = fin & ~lost & ~bad & ~st[17] & ~st[18];
    assign      rf_re   = v;

    assign ev_drop  = fin & lost;
    assign ev_sym   = fin & ~lost & st[14];
    assign ev_len   = fin & ~lost & ~st[14] & (st[12] | st[13]);
    assign ev_align = fin & ~lost & ~st[14] & ~st[12] & ~st[13] & st[11] & st[16];
    assign ev_crc   = fin & ~lost & ~st[14] & ~st[12] & ~st[13] & st[11] & ~st[16];
    assign ev_pause = fin & ~lost & ~bad & st[18];
    assign ev_ok    = commit;

    // what the frame is, for the checksum flags and the timestamp
    wire        p_vlan, p_ip4, p_tcp, p_udp, p_frag, p_l4done, p_udp0, p_ptp;
    wire [15:0] p_ipsum, p_l4sum;
    wire [10:0] p_need;
    frame_parse u_parse (
        .clk(clk), .rst_n(rst_n), .clr(fin), .v(v & ~eof), .d(st),
        .vlan(p_vlan), .is_ip4(p_ip4), .ip_sum(p_ipsum), .l4_tcp(p_tcp), .l4_udp(p_udp),
        .frag(p_frag), .l4_done(p_l4done), .l4_sum(p_l4sum), .udp_zero(p_udp0), .need_len(p_need),
        .ptp(p_ptp), .ptp_msg(ptp_msg), .ptp_seq(ptp_seq)
    );
    wire [10:0] flen   = st[10:0];
    wire        ip_chk = p_ip4 & (flen >= (p_vlan ? 11'd38 : 11'd34));
    wire        ip_ok  = ip_chk & (p_ipsum == 16'hFFFF);
    wire        l4_chk = ip_chk & (p_tcp | p_udp) & ~p_frag & p_l4done & (flen >= p_need)
                       & ~(p_udp & p_udp0);
    wire        l4_ok  = l4_chk & (p_l4sum == 16'hFFFF);
    wire [31:0] hdr    = {13'd0, l4_ok, l4_chk, ip_ok, ip_chk, p_ptp, st[21], st[20], st[19], flen};
    assign      ptp_keep = commit & p_ptp & ~ptp_msg[3];

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            drop <= 1'b0; xoff <= 1'b0;
        end else begin
            if (fin)                           drop <= 1'b0;
            else if (v && !eof && !fb_w_ready) drop <= 1'b1;
            if (!fc_tx_en)                         xoff <= 1'b0;
            else if (level[9:1] >= {1'b0, wm_hi}) xoff <= 1'b1;
            else if (level[9:1] <= {1'b0, wm_lo}) xoff <= 1'b0;
        end

    // ---------------- buffer -> stream ----------------
    wire        r_hdr_valid, r_valid, r_last, r_done;
    wire [31:0] r_hdr, r_data;
    wire [1:0]  r_nb;
    wire        ra_u, ri_u, rp_u; wire [3:0] wm_u;

    assign m_tvalid = r_valid;
    assign m_tdata  = r_data;
    assign m_tlast  = r_last;
    assign m_tkeep  = (r_nb == 2'd0) ? 4'b0001 : (r_nb == 2'd1) ? 4'b0011 : (r_nb == 2'd2) ? 4'b0111 : 4'b1111;
    assign m_tuser  = r_hdr[18:11];

    frame_buf u_buf (
        .clk(clk), .rst_n(rst_n),
        .w_valid(w_valid), .w_data(st), .w_ready(fb_w_ready),
        .w_commit(commit), .w_hdr(hdr), .w_abort(fin & ~commit),
        .w_patch(1'b0), .w_patch_idx(9'd0), .w_patch_data(32'd0), .w_patch_mask(4'd0), .level(level),
        .r_enable(1'b1), .r_avail(ra_u), .r_idle(ri_u), .r_parked(rp_u),
        .r_hdr_valid(r_hdr_valid), .r_hdr(r_hdr),
        .r_valid(r_valid), .r_data(r_data), .r_nb(r_nb), .r_last(r_last), .r_ready(m_tready),
        .r_done(r_done), .r_release(r_done), .r_rewind(1'b0), .r_incr(1'b1),
        .s0_en(s0_en), .s0_addr(s0_addr), .s0_din(s0_din), .s0_wmask(wm_u),
        .s1_en(s1_en), .s1_addr(s1_addr), .s1_dout(s1_dout)
    );

    wire unused = &{1'b0, ra_u, ri_u, rp_u, wm_u, r_hdr_valid, 1'b0};
endmodule
`default_nettype wire
