// Transmit path in the host clock domain: AXI4-Stream (32 bit) -> two frame buffers that
// share the transmit SRAM -> 32-bit words for the MAC.
//
// s_tuser is read with the first word of a frame:
//   [0] queue: 0 = normal (up to 1518 bytes), 1 = express (up to 500 bytes), sent first
//   [1] keep a transmit timestamp for this frame
//   [2] fill in the IPv4 header checksum and the TCP/UDP checksum (the fields must be zero)
// A frame is committed to its buffer when its last word has arrived, and only committed
// frames are handed to the MAC (store and forward). Too long frames are dropped while they
// arrive. Between frames the scheduler picks the express queue first; with the time-aware
// shaper on, a queue also needs an open gate and enough time left in the gate window.
// In half duplex the frame stays in the buffer until the MAC reports how it went, and is
// sent again after a collision.
`default_nettype none
module tx_path (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] s_tdata,      // first byte in [7:0]
    input  wire [3:0]  s_tkeep,      // all ones except on the last word: 0001, 0011, 0111, 1111
    input  wire        s_tlast,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire [2:0]  s_tuser,

    input  wire        half,
    input  wire        gmii,

    // time-aware shaper
    input  wire        qbv_en,
    input  wire        speed10,
    input  wire [1:0]  gate,
    input  wire [23:0] gate_rem,
    input  wire [15:0] guard,

    output wire [35:0] tf_wdata,     // {timestamp request, last, bytes-1, data}
    output wire        tf_we,
    input  wire        tf_full,

    input  wire [2:0]  vd_rdata,     // verdicts from the MAC, see mac_tx
    input  wire        vd_empty,
    output wire        vd_re,

    output wire        s0_en,
    output wire [8:0]  s0_addr,
    output wire [31:0] s0_din,
    output wire [3:0]  s0_wmask,
    output wire        s1_en,
    output wire [8:0]  s1_addr,
    input  wire [31:0] s1_dout,

    output wire [9:0]  level,        // both queues together
    output wire        ev_ok,        // one-cycle pulses for the statistics
    output wire        ev_drop,
    output wire        ev_col,
    output wire        ev_pause,
    output wire        vd_any,       // a frame (not a PAUSE frame) has ended ...
    output wire        vd_ok         // ... without error
);
    localparam [2:0] VD_OK = 3'd0, VD_RETRY = 3'd1, VD_EXCESS = 3'd2, VD_LATE = 3'd3,
                     VD_UNDERRUN = 3'd4, VD_PAUSE = 3'd5;
    localparam [10:0] MAX0 = 11'd1518, MAX1 = 11'd500;
    localparam [8:0]  Q1_BASE = 9'd384;

    // ---------------- stream -> buffer ----------------
    localparam I_DATA = 2'd0, I_IPSUM = 2'd1, I_L4SUM = 2'd2, I_COMMIT = 2'd3;
    reg [1:0]  ist;
    reg        first;          // the next word starts a frame
    reg        q_r, ts_r, cs_r;
    reg [10:0] len;
    reg        discard;

    wire       q_sel  = first ? s_tuser[0] : q_r;
    wire [1:0] fb_w_ready;
    assign     s_tready = (ist == I_DATA) & (discard | fb_w_ready[q_sel]);
    wire       take   = s_tvalid & s_tready;
    wire [2:0] nbytes = s_tkeep[3] ? 3'd4 : s_tkeep[2] ? 3'd3 : s_tkeep[1] ? 3'd2 : 3'd1;
    wire [10:0] len_n = len + {8'd0, nbytes};
    // room left in the frame; kept in a register so that the length check on the word that is
    // arriving is a three-bit comparison (the stream inputs come late in the cycle)
    reg  [10:0] left;
    wire [10:0] left_b = first ? (s_tuser[0] ? MAX1 : MAX0) : left;
    wire       over   = take & ~discard & ~first & (left[10:3] == 8'd0) & (left[2:0] < nbytes);
    wire       w_valid = take & ~discard & ~over;

    // checksums of the frame that is arriving
    wire        p_vlan, p_ip4, p_tcp, p_udp, p_frag, p_l4done;
    wire [15:0] p_ipsum, p_l4sum;
    wire [10:0] p_need;
    wire        pu0, pu1; wire [3:0] pu2; wire [15:0] pu3;
    frame_parse u_parse (
        .clk(clk), .rst_n(rst_n), .clr((ist == I_COMMIT) | over), .v(w_valid), .d(s_tdata),
        .vlan(p_vlan), .is_ip4(p_ip4), .ip_sum(p_ipsum), .l4_tcp(p_tcp), .l4_udp(p_udp),
        .frag(p_frag), .l4_done(p_l4done), .l4_sum(p_l4sum), .udp_zero(pu0), .need_len(p_need),
        .ptp(pu1), .ptp_msg(pu2), .ptp_seq(pu3)
    );
    wire        ip_do   = cs_r & p_ip4 & (len >= (p_vlan ? 11'd38 : 11'd34));
    // the checksum field itself must be inside the frame (TCP: 18 bytes into the segment, UDP: 8)
    wire [10:0] l4_min  = (p_vlan ? 11'd38 : 11'd34) + (p_tcp ? 11'd18 : 11'd8);
    wire        l4_do   = ip_do & (p_tcp | p_udp) & ~p_frag & p_l4done & (len >= p_need) & (len >= l4_min);
    wire [15:0] ip_ck   = ~p_ipsum;
    wire [15:0] l4_ck0  = ~p_l4sum;
    wire [15:0] l4_ck   = (p_udp && l4_ck0 == 16'd0) ? 16'hFFFF : l4_ck0;
    wire        patch   = ((ist == I_IPSUM) & ip_do) | ((ist == I_L4SUM) & l4_do);
    wire [8:0]  patch_idx  = (ist == I_IPSUM) ? (p_vlan ? 9'd7 : 9'd6)
                           : p_udp ? (p_vlan ? 9'd11 : 9'd10) : (p_vlan ? 9'd13 : 9'd12);
    wire [3:0]  patch_mask = (ist == I_L4SUM && p_tcp) ? 4'b1100 : 4'b0011;
    wire [31:0] patch_data = (ist == I_IPSUM) ? {16'd0, ip_ck[7:0], ip_ck[15:8]}
                           : p_tcp ? {l4_ck[7:0], l4_ck[15:8], 16'd0} : {16'd0, l4_ck[7:0], l4_ck[15:8]};

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ist <= I_DATA; first <= 1'b1; q_r <= 1'b0; ts_r <= 1'b0; cs_r <= 1'b0;
            len <= 11'd0; discard <= 1'b0; left <= 11'd0;
        end else case (ist)
            I_DATA: if (take) begin
                left <= left_b - {8'd0, nbytes};
                if (first) begin q_r <= s_tuser[0]; ts_r <= s_tuser[1]; cs_r <= s_tuser[2]; end
                first <= s_tlast;
                if (discard) begin
                    if (s_tlast) discard <= 1'b0;
                end else if (over) begin
                    discard <= ~s_tlast; len <= 11'd0;
                end else begin
                    len <= len_n;
                    if (s_tlast) ist <= I_IPSUM;
                end
            end
            I_IPSUM:  ist <= I_L4SUM;
            I_L4SUM:  ist <= I_COMMIT;
            default: begin ist <= I_DATA; len <= 11'd0; end
        endcase

    // ---------------- the two queues ----------------
    wire [1:0]  r_avail, r_idle, r_parked, r_valid, r_last, r_done, fb_s0_en, fb_s1_en, r_hv;
    wire [63:0] r_hdr, r_data, fb_s0_din;
    wire [3:0]  r_nb;
    wire [17:0] fb_s0_addr, fb_s1_addr;
    wire [7:0]  fb_s0_wmask;
    wire [19:0] fb_level;
    reg  [1:0]  r_enable;
    wire [1:0]  r_ready, r_release, r_rewind;

    genvar g;
    generate for (g = 0; g < 2; g = g + 1) begin : q
        frame_buf #(.BASE(g ? Q1_BASE : 9'd0), .WORDS(g ? 10'd128 : 10'd384)) u_buf (
            .clk(clk), .rst_n(rst_n),
            .w_valid(w_valid & (q_sel == g)), .w_data(s_tdata), .w_ready(fb_w_ready[g]),
            .w_commit((ist == I_COMMIT) & (q_r == g)), .w_hdr({20'd0, ts_r, len}),
            .w_abort(over & (q_sel == g)),
            .w_patch(patch & (q_r == g)), .w_patch_idx(patch_idx), .w_patch_data(patch_data),
            .w_patch_mask(patch_mask), .level(fb_level[10*g +: 10]),
            .r_enable(r_enable[g]), .r_avail(r_avail[g]), .r_idle(r_idle[g]), .r_parked(r_parked[g]),
            .r_hdr_valid(r_hv[g]), .r_hdr(r_hdr[32*g +: 32]),
            .r_valid(r_valid[g]), .r_data(r_data[32*g +: 32]), .r_nb(r_nb[2*g +: 2]), .r_last(r_last[g]),
            .r_ready(r_ready[g]), .r_done(r_done[g]), .r_release(r_release[g]), .r_rewind(r_rewind[g]),
            .r_incr(1'b0),
            .s0_en(fb_s0_en[g]), .s0_addr(fb_s0_addr[9*g +: 9]), .s0_din(fb_s0_din[32*g +: 32]),
            .s0_wmask(fb_s0_wmask[4*g +: 4]),
            .s1_en(fb_s1_en[g]), .s1_addr(fb_s1_addr[9*g +: 9]), .s1_dout(s1_dout)
        );
    end endgenerate

    // one writer and one reader at a time, so the memory ports are simply shared
    assign s0_en    = fb_s0_en[0] | fb_s0_en[1];
    assign s0_addr  = fb_s0_en[1] ? fb_s0_addr[17:9]  : fb_s0_addr[8:0];
    assign s0_din   = fb_s0_en[1] ? fb_s0_din[63:32]  : fb_s0_din[31:0];
    assign s0_wmask = fb_s0_en[1] ? fb_s0_wmask[7:4]  : fb_s0_wmask[3:0];
    assign s1_en    = fb_s1_en[0] | fb_s1_en[1];
    assign s1_addr  = fb_s1_en[1] ? fb_s1_addr[17:9]  : fb_s1_addr[8:0];
    assign level    = fb_level[9:0] + fb_level[19:10];

    // ---------------- scheduler ----------------
    // time on the wire: preamble, frame (at least 60 bytes), FCS and gap
    function [23:0] wire_ns(input [10:0] n);
        reg [11:0] bytes;
        begin
            bytes = ((n < 11'd60) ? 12'd60 : {1'b0, n}) + 12'd24;
            wire_ns = gmii    ? {9'd0, bytes, 3'd0}
                    : speed10 ? ({3'd0, bytes, 9'd0} + {4'd0, bytes, 8'd0} + {7'd0, bytes, 5'd0})
                    :           ({6'd0, bytes, 6'd0} + {8'd0, bytes, 4'd0});
        end
    endfunction
    wire [23:0] need0 = wire_ns(r_hdr[10:0])  + {8'd0, guard};
    wire [23:0] need1 = wire_ns(r_hdr[42:32]) + {8'd0, guard};
    wire [1:0]  fits  = {~qbv_en | (gate[1] & (need1 <= gate_rem)),
                         ~qbv_en | (gate[0] & (need0 <= gate_rem))};
    wire [1:0]  loading = ~r_idle & ~r_parked & ~r_done;

    reg        act_v;          // a frame is being handed to the MAC
    reg        act_q;
    wire       can_start = ~act_v & (loading == 2'b00);
    wire [1:0] ready_q   = r_parked & r_hv & fits;
    // an express frame that is waiting gets its header loaded before anything else starts
    wire       go        = can_start & (ready_q != 2'b00) & ~r_avail[1];

    always @* begin
        r_enable = 2'b00;
        if (can_start && r_avail[1])                              r_enable = 2'b10;
        else if (can_start && ready_q == 2'b00 && r_avail[0])     r_enable = 2'b01;
    end

    wire       vd_v   = ~vd_empty;
    wire       a_done = act_v & r_done[act_q];
    wire       a_rel  = a_done & (~half | (vd_v & (vd_rdata != VD_RETRY)));
    wire       a_rew  = a_done & half & vd_v & (vd_rdata == VD_RETRY);

    assign r_ready   = {act_v & act_q & ~tf_full, act_v & ~act_q & ~tf_full};
    assign r_release = {a_rel & act_q, a_rel & ~act_q};
    assign r_rewind  = {a_rew & act_q, a_rew & ~act_q};

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            act_v <= 1'b0; act_q <= 1'b0;
        end else if (!act_v) begin
            if (go) begin act_v <= 1'b1; act_q <= ready_q[1]; end
        end else if (a_rel) act_v <= 1'b0;

    assign tf_we    = act_v & r_valid[act_q] & ~tf_full;
    assign tf_wdata = act_q ? {r_hdr[43], r_last[1], r_nb[3:2], r_data[63:32]}
                            : {r_hdr[11], r_last[0], r_nb[1:0], r_data[31:0]};

    // ---------------- verdicts ----------------
    assign vd_re    = vd_v & (~half | a_done);
    assign ev_ok    = vd_re & (vd_rdata == VD_OK);
    assign ev_col   = vd_re & ((vd_rdata == VD_RETRY) | (vd_rdata == VD_EXCESS) | (vd_rdata == VD_LATE));
    assign ev_drop  = over | (vd_re & ((vd_rdata == VD_EXCESS) | (vd_rdata == VD_LATE) | (vd_rdata == VD_UNDERRUN)));
    assign ev_pause = vd_re & (vd_rdata == VD_PAUSE);
    assign vd_any   = vd_re & (vd_rdata != VD_PAUSE);
    assign vd_ok    = vd_re & (vd_rdata == VD_OK);

    wire unused = &{1'b0, pu0, pu1, pu2, pu3, 1'b0};
endmodule
`default_nettype wire
