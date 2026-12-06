// Receive path in the host clock domain: words and status from the MAC -> frame buffer
// (SRAM) -> host byte stream.
//
// The data words of a frame are written to the buffer as they arrive; the status word that
// follows decides: a good frame for this station is committed, everything else is thrown
// away and counted. The host therefore only ever sees complete, good frames, without FCS.
// The fill level drives the PAUSE request (xoff) with two watermarks.
`default_nettype none
module rx_path (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [32:0] rf_rdata,     // from mac_rx: {0, data} or {1, status}
    input  wire        rf_empty,
    output wire        rf_re,

    output wire [7:0]  rx_data,
    output wire        rx_valid,
    output wire        rx_last,
    input  wire        rx_ready,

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
    output wire        ev_align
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
    wire        fin     = v & eof;
    wire        commit  = fin & ~lost & ~bad & ~st[17] & ~st[18];
    assign      rf_re   = v;

    assign ev_drop  = fin & lost;
    assign ev_sym   = fin & ~lost & st[14];
    assign ev_len   = fin & ~lost & ~st[14] & (st[12] | st[13]);
    assign ev_align = fin & ~lost & ~st[14] & ~st[12] & ~st[13] & st[11] & st[16];
    assign ev_crc   = fin & ~lost & ~st[14] & ~st[12] & ~st[13] & st[11] & ~st[16];
    assign ev_pause = fin & ~lost & ~bad & st[18];
    assign ev_ok    = commit;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            drop <= 1'b0; xoff <= 1'b0;
        end else begin
            if (fin)                          drop <= 1'b0;
            else if (v && !eof && !fb_w_ready) drop <= 1'b1;
            if (!fc_tx_en)                         xoff <= 1'b0;
            else if (level[9:1] >= {1'b0, wm_hi}) xoff <= 1'b1;
            else if (level[9:1] <= {1'b0, wm_lo}) xoff <= 1'b0;
        end

    // ---------------- buffer -> host stream ----------------
    wire        r_hdr_valid, r_valid, r_last, r_done;
    wire [31:0] r_hdr, r_data;
    wire [1:0]  r_nb;
    reg  [1:0]  bi;
    wire        lastb = (bi == r_nb);
    wire        take  = r_valid & rx_ready;

    assign rx_valid = r_valid;
    assign rx_data  = r_data[8*bi +: 8];
    assign rx_last  = r_last & lastb;

    always @(posedge clk or negedge rst_n)
        if (!rst_n)    bi <= 2'd0;
        else if (take) bi <= lastb ? 2'd0 : bi + 2'd1;

    frame_buf u_buf (
        .clk(clk), .rst_n(rst_n),
        .w_valid(w_valid), .w_data(st), .w_ready(fb_w_ready),
        .w_commit(commit), .w_hdr(st), .w_abort(fin & ~commit), .level(level),
        .r_enable(1'b1), .r_hdr_valid(r_hdr_valid), .r_hdr(r_hdr),
        .r_valid(r_valid), .r_data(r_data), .r_nb(r_nb), .r_last(r_last), .r_ready(take & lastb),
        .r_done(r_done), .r_release(r_done), .r_rewind(1'b0),
        .s0_en(s0_en), .s0_addr(s0_addr), .s0_din(s0_din),
        .s1_en(s1_en), .s1_addr(s1_addr), .s1_dout(s1_dout)
    );
endmodule
`default_nettype wire
