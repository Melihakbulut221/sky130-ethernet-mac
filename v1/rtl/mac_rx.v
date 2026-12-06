// Receive side of the MAC, in the MII receive clock domain.
// Finds preamble + SFD, assembles nibbles into bytes, filters on the
// destination address, checks the FCS and strips it. Bytes go to the RX
// FIFO as {err, last, data}. There is no frame buffer: a frame is handed to
// the host while it is still arriving, and the verdict (err) comes with the
// last byte.
`default_nettype none
module mac_rx (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [3:0]  mii_rxd,
    input  wire        mii_rx_dv,
    input  wire        mii_rx_er,

    input  wire        enable,
    input  wire        promisc,
    input  wire        multi,
    input  wire [47:0] mac_addr,      // [47:40] is the first byte on the wire

    output reg         fifo_we,
    output reg  [9:0]  fifo_wdata,    // {err, last, data}
    input  wire        fifo_full,

    output reg         ok_tgl,        // toggles per good accepted frame
    output reg         err_tgl        // toggles per bad accepted frame
);
    localparam S_IDLE = 3'd0, S_PRE = 3'd1, S_DATA = 3'd2, S_DROP = 3'd3, S_TERM = 3'd4;
    localparam [10:0] MAX_LEN = 11'd1522;   // with FCS, one VLAN tag allowed
    localparam [31:0] RESIDUE = 32'hDEBB20E3;

    reg [3:0] rxd_r;
    reg       dv_r, er_r, dv_d;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin rxd_r <= 4'h0; dv_r <= 1'b0; er_r <= 1'b0; dv_d <= 1'b0; end
        else begin rxd_r <= mii_rxd; dv_r <= mii_rx_dv; er_r <= mii_rx_er; dv_d <= dv_r; end

    reg [2:0]  state;
    reg        phase;
    reg [3:0]  lo;
    reg [10:0] cnt;                      // bytes received so far
    reg [7:0]  sr0, sr1, sr2, sr3, sr4;  // 5-byte delay: 4 FCS bytes + the last data byte
    reg [31:0] crc;
    reg        f_er, f_ovf, f_long;
    reg        m_uni, m_bc, m_mc, accept;
    reg        term_err;

    wire [31:0] crc_n;
    crc32_nibble u_crc (.crc_in(crc), .d(rxd_r), .crc_out(crc_n));

    wire       byte_stb = (state == S_DATA) & dv_r & phase;
    wire [7:0] byte_in  = {rxd_r, lo};
    wire       eof      = (state == S_DATA) & ~dv_r;

    reg [7:0] addr_byte;
    always @* case (cnt[2:0])
        3'd0:    addr_byte = mac_addr[47:40];
        3'd1:    addr_byte = mac_addr[39:32];
        3'd2:    addr_byte = mac_addr[31:24];
        3'd3:    addr_byte = mac_addr[23:16];
        3'd4:    addr_byte = mac_addr[15:8];
        default: addr_byte = mac_addr[7:0];
    endcase

    wire uni_n    = m_uni & (byte_in == addr_byte);
    wire bc_n     = m_bc  & (byte_in == 8'hFF);
    wire acc_now  = promisc | uni_n | bc_n | (multi & m_mc);
    wire acc_w    = (cnt == 11'd5) ? acc_now : accept;

    wire frame_err = f_er | f_ovf | f_long | phase | (crc != RESIDUE) | (cnt < 11'd64);
    wire deliver   = accept & (cnt >= 11'd6);

    // FIFO write decisions
    reg set_ovf;
    always @* begin
        fifo_we    = 1'b0;
        fifo_wdata = {2'b00, sr4};
        set_ovf    = 1'b0;
        if (byte_stb && cnt >= 11'd5 && !f_long) begin
            if (acc_w && !f_ovf) begin
                if (fifo_full) set_ovf = 1'b1;
                else           fifo_we = 1'b1;
            end
        end else if (eof && deliver) begin
            fifo_wdata = {frame_err, 1'b1, sr4};
            fifo_we    = ~fifo_full;
        end else if (state == S_TERM) begin
            fifo_wdata = {term_err, 1'b1, sr4};
            fifo_we    = ~fifo_full;
        end
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            state <= S_IDLE; phase <= 1'b0; lo <= 4'h0; cnt <= 11'd0;
            sr0 <= 8'h0; sr1 <= 8'h0; sr2 <= 8'h0; sr3 <= 8'h0; sr4 <= 8'h0;
            crc <= 32'hFFFFFFFF; f_er <= 1'b0; f_ovf <= 1'b0; f_long <= 1'b0;
            m_uni <= 1'b0; m_bc <= 1'b0; m_mc <= 1'b0; accept <= 1'b0; term_err <= 1'b0;
            ok_tgl <= 1'b0; err_tgl <= 1'b0;
        end else begin
            case (state)
            S_IDLE: begin
                if (dv_r) state <= (!dv_d && enable && rxd_r == 4'h5) ? S_PRE : S_DROP;
            end
            S_PRE: begin
                phase <= 1'b0; cnt <= 11'd0; crc <= 32'hFFFFFFFF;
                f_er <= 1'b0; f_ovf <= 1'b0; f_long <= 1'b0;
                m_uni <= 1'b1; m_bc <= 1'b1; m_mc <= 1'b0; accept <= 1'b0;
                if (!dv_r)               state <= S_IDLE;
                else if (rxd_r == 4'hD)  state <= S_DATA;
                else if (rxd_r != 4'h5)  state <= S_DROP;
            end
            S_DATA: begin
                if (dv_r) begin
                    crc <= crc_n;
                    if (er_r) f_er <= 1'b1;
                    phase <= ~phase;
                    if (!phase) lo <= rxd_r;
                    else begin
                        sr0 <= byte_in; sr1 <= sr0; sr2 <= sr1; sr3 <= sr2; sr4 <= sr3;
                        if (cnt != 11'h7FF) cnt <= cnt + 11'd1;
                        if (cnt >= MAX_LEN) f_long <= 1'b1;
                        if (cnt == 11'd0) m_mc <= byte_in[0];
                        if (cnt <= 11'd5) begin m_uni <= uni_n; m_bc <= bc_n; end
                        if (cnt == 11'd5) accept <= acc_now;
                        if (set_ovf) f_ovf <= 1'b1;
                    end
                end else begin
                    if (deliver) begin
                        if (frame_err) err_tgl <= ~err_tgl;
                        else           ok_tgl  <= ~ok_tgl;
                        if (fifo_full) begin state <= S_TERM; term_err <= frame_err; end
                        else           state <= S_IDLE;
                    end else state <= S_IDLE;
                end
            end
            S_DROP: if (!dv_r) state <= S_IDLE;
            S_TERM: if (!fifo_full) state <= dv_r ? S_DROP : S_IDLE;
            default: state <= S_IDLE;
            endcase
        end
endmodule
`default_nettype wire
