// Transmit path in the host clock domain: host byte stream -> frame buffer (SRAM) ->
// 32-bit words for the MAC.
//
// A frame is committed to the buffer when its last byte has arrived, and only committed
// frames are handed to the MAC (store and forward), so a slow host can not cause an underrun.
// Frames longer than MAX_LEN bytes (without FCS) are dropped while they arrive.
// In half duplex the frame stays in the buffer until the MAC reports how it went, and is
// sent again after a collision.
`default_nettype none
module tx_path #(
    parameter [10:0] MAX_LEN = 11'd1514
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  tx_data,
    input  wire        tx_valid,
    input  wire        tx_last,
    output wire        tx_ready,

    input  wire        half,

    output wire [34:0] tf_wdata,     // {last, bytes-1, data}
    output wire        tf_we,
    input  wire        tf_full,

    input  wire [2:0]  vd_rdata,     // verdicts from the MAC, see mac_tx
    input  wire        vd_empty,
    output wire        vd_re,

    output wire        s0_en,
    output wire [8:0]  s0_addr,
    output wire [31:0] s0_din,
    output wire        s1_en,
    output wire [8:0]  s1_addr,
    input  wire [31:0] s1_dout,

    output wire [9:0]  level,
    output wire        ev_ok,        // one-cycle pulses for the statistics
    output wire        ev_drop,
    output wire        ev_col,
    output wire        ev_pause
);
    localparam [2:0] VD_OK = 3'd0, VD_RETRY = 3'd1, VD_EXCESS = 3'd2, VD_LATE = 3'd3,
                     VD_UNDERRUN = 3'd4, VD_PAUSE = 3'd5;

    // ---------------- host stream -> words ----------------
    reg [1:0]  bi;
    reg [23:0] wr;
    reg [10:0] len;
    reg [10:0] hdr_len;
    reg        cpend;          // commit in this cycle
    reg        discard;        // swallowing the rest of an oversize frame

    wire        fb_w_ready;
    assign      tx_ready = discard | (fb_w_ready & ~cpend);
    wire        take     = tx_valid & tx_ready;
    wire        over     = take & ~discard & (len == MAX_LEN);
    wire        w_valid  = take & ~discard & ~over & ((bi == 2'd3) | tx_last);
    reg  [31:0] w_data;
    always @* case (bi)
        2'd0:    w_data = {24'd0, tx_data};
        2'd1:    w_data = {16'd0, tx_data, wr[7:0]};
        2'd2:    w_data = {8'd0,  tx_data, wr[15:0]};
        default: w_data = {tx_data, wr};
    endcase

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            bi <= 2'd0; wr <= 24'd0; len <= 11'd0; hdr_len <= 11'd0; cpend <= 1'b0; discard <= 1'b0;
        end else begin
            cpend <= 1'b0;
            if (take) begin
                if (discard) begin
                    if (tx_last) discard <= 1'b0;
                end else if (over) begin
                    discard <= ~tx_last; bi <= 2'd0; len <= 11'd0;
                end else begin
                    case (bi)
                        2'd0: wr[7:0]   <= tx_data;
                        2'd1: wr[15:8]  <= tx_data;
                        2'd2: wr[23:16] <= tx_data;
                        default: ;
                    endcase
                    bi  <= bi + 2'd1;
                    len <= len + 11'd1;
                    if (tx_last) begin
                        cpend <= 1'b1; hdr_len <= len + 11'd1; bi <= 2'd0; len <= 11'd0;
                    end
                end
            end
        end

    // ---------------- frame buffer ----------------
    wire        r_hdr_valid, r_valid, r_last, r_done;
    wire [31:0] r_hdr, r_data;
    wire [1:0]  r_nb;
    wire        r_ready   = ~tf_full;
    wire        vd_v      = ~vd_empty;
    // full duplex: free the frame as soon as it is handed over; half duplex: wait for the verdict
    wire        r_release = r_done & (~half | (vd_v & (vd_rdata != VD_RETRY)));
    wire        r_rewind  = r_done & half & vd_v & (vd_rdata == VD_RETRY);

    frame_buf u_buf (
        .clk(clk), .rst_n(rst_n),
        .w_valid(w_valid), .w_data(w_data), .w_ready(fb_w_ready),
        .w_commit(cpend), .w_hdr({21'd0, hdr_len}), .w_abort(over), .level(level),
        .r_enable(1'b1), .r_hdr_valid(r_hdr_valid), .r_hdr(r_hdr),
        .r_valid(r_valid), .r_data(r_data), .r_nb(r_nb), .r_last(r_last), .r_ready(r_ready),
        .r_done(r_done), .r_release(r_release), .r_rewind(r_rewind),
        .s0_en(s0_en), .s0_addr(s0_addr), .s0_din(s0_din),
        .s1_en(s1_en), .s1_addr(s1_addr), .s1_dout(s1_dout)
    );

    assign tf_we    = r_valid & ~tf_full;
    assign tf_wdata = {r_last, r_nb, r_data};

    // ---------------- verdicts ----------------
    assign vd_re    = vd_v & (~half | r_done);
    assign ev_ok    = vd_re & (vd_rdata == VD_OK);
    assign ev_col   = vd_re & ((vd_rdata == VD_RETRY) | (vd_rdata == VD_EXCESS) | (vd_rdata == VD_LATE));
    assign ev_drop  = over | (vd_re & ((vd_rdata == VD_EXCESS) | (vd_rdata == VD_LATE) | (vd_rdata == VD_UNDERRUN)));
    assign ev_pause = vd_re & (vd_rdata == VD_PAUSE);
endmodule
`default_nettype wire
