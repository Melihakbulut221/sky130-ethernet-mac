// Receive side of the MAC, in the receive clock domain (RX_CLK from the PHY: 25 MHz with
// 4-bit MII data, 125 MHz with 8-bit GMII data).
//
// Finds the start of frame, assembles bytes, runs the CRC, applies the address filter and
// recognises PAUSE frames. The frame data goes to the host domain as 32-bit words, followed
// by one status word; the host domain keeps or drops the frame according to the status.
// One word is always held back, so that the four FCS bytes never leave this block and a
// frame rejected by the address filter (decided with the eighth byte) sends no data at all.
//
// Words to the host domain: {0, data[31:0]} with the first byte in bits [7:0], then
// {1, status}:
//   [10:0] length without FCS   [11] CRC error      [12] shorter than 64 bytes
//   [13] longer than MAX_LEN    [14] RX_ER seen     [15] words lost (FIFO full)
//   [16] odd nibble at the end  [17] address filter: not for us
//   [18] PAUSE frame            [19] broadcast      [20] multicast
//   [21] VLAN tag (0x8100) behind the addresses; such frames may be four bytes longer
//
// sfd_tgl toggles at every start-of-frame delimiter (receive timestamp); lpi is high while
// the PHY signals low power idle (RX_DV low, RX_ER high, RXD = 01).
`default_nettype none
module mac_rx #(
    parameter [10:0] MAX_LEN = 11'd1518
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         enable,        // synchronized
    // static while enabled
    input  wire         gmii,
    input  wire         promisc,
    input  wire         multi_all,
    input  wire         hash_en,
    input  wire         fc_rx_en,
    input  wire [47:0]  mac_addr,      // [47:40] is the first byte on the wire
    input  wire [143:0] ex_addr,       // three more exact addresses
    input  wire [2:0]   ex_en,
    input  wire [63:0]  hash,          // bit index: upper six bits of the CRC-32 of the address

    // the pins as sampled by rx_io; they change on the falling edge, so they go
    // straight into flip-flops here
    input  wire [7:0]   rxd,
    input  wire         rx_dv,
    input  wire         rx_er,

    output reg  [32:0]  fifo_wdata,
    output reg          fifo_we,
    input  wire         fifo_full,

    output reg  [15:0]  pq_wdata,      // pause time of a good PAUSE frame
    output reg          pq_we,

    output reg          sfd_tgl,
    output reg          lpi
);
    localparam [31:0] RESIDUE = 32'hDEBB20E3;
    localparam S_WAIT = 3'd0, S_IDLE = 3'd1, S_PRE = 3'd2, S_DATA = 3'd3, S_FIN1 = 3'd4, S_FIN2 = 3'd5;

    reg [7:0]  d_rxd;
    reg        d_dv, d_er;
    reg [2:0]  state;
    reg        nph;            // MII: the low nibble of a byte is waiting in lo
    reg [3:0]  lo;
    reg [10:0] cnt;            // bytes received, saturates
    reg [31:0] crc;
    reg        m_uni, m_bc, m_pda, mc_bit;   // address matches so far
    reg [2:0]  m_x;
    reg [7:0]  a_uni, a_x0, a_x1, a_x2, a_pda;
    reg        p_chk, pq_hi, pq_lo;
    reg [7:0]  p_exp;
    reg [23:0] w;              // bytes of the word being filled
    reg [31:0] hold;           // last complete word, not yet sent
    reg        hv;
    reg        acc;            // data of this frame is passed on
    reg        filt_ok, pcand, pmatch, is_bc, is_mc;
    reg        long, er_seen, ovf, dribble;
    reg        vl1, vlan;
    reg [15:0] pq;
    reg        st_pend;
    reg [31:0] status;

    wire sym_sfd = gmii ? (d_rxd == 8'hD5) : (d_rxd[3:0] == 4'hD);
    wire sym_pre = gmii ? (d_rxd == 8'h55) : (d_rxd[3:0] == 4'h5);

    wire       bv = (state == S_DATA) & d_dv & (gmii | nph);
    wire [7:0] b  = gmii ? d_rxd : {d_rxd[3:0], lo};

    wire [31:0] crc_n;
    crc32_byte u_crc (.crc_in(crc), .d(b), .crc_out(crc_n));

    // address filter: every address byte is compared as it arrives, so that the verdict
    // after the sixth byte only has to combine a few flags. The bytes to compare with are
    // selected one byte ahead (a_uni ... a_pda are registers), and so is the byte of the
    // PAUSE type and opcode (p_chk, p_exp).
    reg  [7:0] n_uni, n_x0, n_x1, n_x2, n_pda;   // address bytes at position a_idx
    wire [2:0] a_idx = (state == S_DATA) ? cnt[2:0] + 3'd1 : 3'd0;
    always @* begin
        case (a_idx)
            3'd0: begin n_uni = mac_addr[47:40]; n_x0 = ex_addr[47:40]; n_x1 = ex_addr[95:88]; n_x2 = ex_addr[143:136]; n_pda = 8'h01; end
            3'd1: begin n_uni = mac_addr[39:32]; n_x0 = ex_addr[39:32]; n_x1 = ex_addr[87:80]; n_x2 = ex_addr[135:128]; n_pda = 8'h80; end
            3'd2: begin n_uni = mac_addr[31:24]; n_x0 = ex_addr[31:24]; n_x1 = ex_addr[79:72]; n_x2 = ex_addr[127:120]; n_pda = 8'hC2; end
            3'd3: begin n_uni = mac_addr[23:16]; n_x0 = ex_addr[23:16]; n_x1 = ex_addr[71:64]; n_x2 = ex_addr[119:112]; n_pda = 8'h00; end
            3'd4: begin n_uni = mac_addr[15:8];  n_x0 = ex_addr[15:8];  n_x1 = ex_addr[63:56]; n_x2 = ex_addr[111:104]; n_pda = 8'h00; end
            default: begin n_uni = mac_addr[7:0]; n_x0 = ex_addr[7:0];  n_x1 = ex_addr[55:48]; n_x2 = ex_addr[103:96]; n_pda = 8'h01; end
        endcase
    end
    wire       m_ex   = (ex_en[0] & m_x[0]) | (ex_en[1] & m_x[1]) | (ex_en[2] & m_x[2]);
    wire       m_mc   = mc_bit & ~m_bc;
    wire [5:0] h_idx  = ~crc_n[31:26];
    reg  [5:0] h_q;            // hash index of the bytes so far, in flip-flops of its own
    reg        m_hash;         // hash table bit of this address: looked up with the seventh byte,
                               // used with the eighth, so that the lookup has a cycle of its own
    wire       f_ok   = promisc | m_uni | m_ex | m_bc | (m_mc & (multi_all | (hash_en & m_hash)));

    // the verdict on a frame is formed in S_FIN2; counter and CRC stand still from the end
    // of the data on, so these three are registered (valid from S_FIN1 on)
    reg         crc_ok, runt;
    reg  [10:0] len;
    wire        good    = crc_ok & ~runt & ~long & ~er_seen;
    wire        pause   = pcand & pmatch;

    wire        lost    = fifo_we & fifo_full & ~fifo_wdata[32];   // a data word found the FIFO full

    // The held word leaves in two steps: it is copied to the FIFO data register when the
    // next word is complete (or the frame ends), and written one clock later if the frame is
    // accepted. The verdict of the address filter falls together with the first copy.
    //
    // xw and xwe are the word and its write strobe as this block forms them; fifo_wdata and
    // fifo_we repeat them one clock later. The FIFO can be half a millimetre away, and this
    // way the word crosses that distance from flip-flop to flip-flop, not behind the logic
    // that decides in the same cycle whether a word is complete.
    reg         cap;           // copy the held word
    reg         pp;            // a copied word waits for its write strobe
    reg  [32:0] xw;
    reg         xwe;
    always @* begin
        cap = 1'b0;
        if (bv && cnt[1:0] == 2'd3 && hv) cap = 1'b1;
        if (state == S_FIN1 && cnt[1:0] != 2'd0 && hv) cap = 1'b1;
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            d_rxd <= 8'd0; d_dv <= 1'b0; d_er <= 1'b0;
            crc_ok <= 1'b0; runt <= 1'b0; len <= 11'd0; m_hash <= 1'b0; pp <= 1'b0;
            state <= S_WAIT; nph <= 1'b0; lo <= 4'd0; cnt <= 11'd0; crc <= 32'hFFFFFFFF;
            m_uni <= 1'b0; m_bc <= 1'b0; m_pda <= 1'b0; mc_bit <= 1'b0; m_x <= 3'd0;
            a_uni <= 8'd0; a_x0 <= 8'd0; a_x1 <= 8'd0; a_x2 <= 8'd0; a_pda <= 8'd0;
            p_chk <= 1'b0; p_exp <= 8'd0; h_q <= 6'd0; pq_hi <= 1'b0; pq_lo <= 1'b0;
            w <= 24'd0; hold <= 32'd0; hv <= 1'b0; acc <= 1'b0;
            filt_ok <= 1'b0; pcand <= 1'b0; pmatch <= 1'b0; is_bc <= 1'b0; is_mc <= 1'b0;
            long <= 1'b0; er_seen <= 1'b0; ovf <= 1'b0; dribble <= 1'b0; pq <= 16'd0;
            st_pend <= 1'b0; status <= 32'd0;
            fifo_wdata <= 33'd0; fifo_we <= 1'b0; pq_wdata <= 16'd0; pq_we <= 1'b0;
            xw <= 33'd0; xwe <= 1'b0;
            vl1 <= 1'b0; vlan <= 1'b0; sfd_tgl <= 1'b0; lpi <= 1'b0;
        end else begin
            d_rxd <= rxd; d_dv <= rx_dv; d_er <= rx_er;
            crc_ok <= (crc == RESIDUE); runt <= (cnt < 11'd64); len <= cnt - 11'd4;
            lpi <= ~d_dv & d_er & (gmii ? (d_rxd == 8'h01) : (d_rxd[3:0] == 4'h1));
            pq_we <= 1'b0;

            // one write port into the FIFO: data first, the status word when there is room
            // (and no write is on its way that could take that room)
            fifo_wdata <= xw; fifo_we <= xwe;
            xwe <= 1'b0; pp <= 1'b0;
            if (cap) begin
                xw <= {1'b0, hold}; pp <= ~long;
            end
            if (pp) begin
                xwe <= acc;
            end else if (!cap && st_pend && !fifo_full && !fifo_we && !xwe) begin
                xwe <= 1'b1; xw <= {1'b1, status}; st_pend <= 1'b0;
            end
            if (state != S_DATA || bv) begin
                a_uni <= n_uni; a_x0 <= n_x0; a_x1 <= n_x1; a_x2 <= n_x2; a_pda <= n_pda;
            end
            case (state)
            S_WAIT: if (!d_dv) state <= S_IDLE;
            S_IDLE, S_PRE: begin
                nph <= 1'b0; cnt <= 11'd0; crc <= 32'hFFFFFFFF; hv <= 1'b0; acc <= 1'b0;
                filt_ok <= 1'b0; pcand <= 1'b0; pmatch <= 1'b1; is_bc <= 1'b0; is_mc <= 1'b0;
                m_uni <= 1'b1; m_bc <= 1'b1; m_pda <= 1'b1; m_x <= 3'b111;
                p_chk <= 1'b0; pq_hi <= 1'b0; pq_lo <= 1'b0;
                long <= 1'b0; er_seen <= 1'b0; ovf <= 1'b0; dribble <= 1'b0; vl1 <= 1'b0; vlan <= 1'b0;
                if (!d_dv)                           state <= S_IDLE;
                else if (!enable && state == S_IDLE) state <= S_WAIT;
                else if (sym_sfd) begin              state <= S_DATA; sfd_tgl <= ~sfd_tgl; end
                else if (sym_pre)                    state <= S_PRE;
                else                                 state <= S_WAIT;
            end
            S_DATA: begin
                if (lost) ovf <= 1'b1;
                if (!d_dv) begin
                    dribble <= nph; state <= S_FIN1;
                end else begin
                    if (d_er) er_seen <= 1'b1;
                    if (!gmii) begin nph <= ~nph; if (!nph) lo <= d_rxd[3:0]; end
                end
                if (bv) begin
                    crc <= crc_n;
                    if (cnt != 11'h7FF) cnt <= cnt + 11'd1;
                    if (cnt == (vlan ? MAX_LEN + 11'd4 : MAX_LEN)) long <= 1'b1;
                    if (cnt == 11'd12) vl1  <= (b == 8'h81);
                    if (cnt == 11'd13) vlan <= vl1 & (b == 8'h00);
                    if (cnt < 11'd6) begin
                        if (b != a_uni) m_uni <= 1'b0;
                        if (b != 8'hFF) m_bc  <= 1'b0;
                        if (b != a_pda) m_pda <= 1'b0;
                        if (b != a_x0)  m_x[0] <= 1'b0;
                        if (b != a_x1)  m_x[1] <= 1'b0;
                        if (b != a_x2)  m_x[2] <= 1'b0;
                        if (cnt == 11'd0) mc_bit <= b[0];
                    end
                    h_q <= h_idx;
                    if (cnt == 11'd6) m_hash <= hash[h_q];
                    if (cnt == 11'd7) begin
                        filt_ok <= f_ok; is_bc <= m_bc; is_mc <= m_mc;
                        pcand   <= fc_rx_en & (m_pda | m_uni);
                        acc     <= f_ok | (fc_rx_en & m_pda);
                    end
                    // type 8808h and opcode 0001h in bytes 12 to 15
                    p_chk <= (cnt >= 11'd11) & (cnt <= 11'd14);
                    case (cnt[1:0])
                        2'd3:    p_exp <= 8'h88;
                        2'd0:    p_exp <= 8'h08;
                        2'd1:    p_exp <= 8'h00;
                        default: p_exp <= 8'h01;
                    endcase
                    if (p_chk && b != p_exp) pmatch <= 1'b0;
                    // pause time in bytes 16 and 17
                    pq_hi <= (cnt == 11'd15);
                    pq_lo <= (cnt == 11'd16);
                    if (pq_hi) pq[15:8] <= b;
                    if (pq_lo) pq[7:0]  <= b;
                    case (cnt)
                        default: ;
                    endcase
                    case (cnt[1:0])
                        2'd0: w[7:0]   <= b;
                        2'd1: w[15:8]  <= b;
                        2'd2: w[23:16] <= b;
                        default: begin hold <= {b, w}; hv <= 1'b1; end
                    endcase
                end
            end
            S_FIN1: begin
                if (lost) ovf <= 1'b1;
                state <= S_FIN2;
            end
            S_FIN2: begin
                status  <= {10'd0, vlan, is_mc, is_bc, pause, ~filt_ok, dribble, ovf | lost, er_seen, long, runt,
                            ~crc_ok, len};
                st_pend <= 1'b1;
                if (good && pause) begin pq_we <= 1'b1; pq_wdata <= pq; end
                state <= d_dv ? S_WAIT : S_IDLE;
            end
            default: state <= S_WAIT;
            endcase
        end
endmodule
`default_nettype wire
