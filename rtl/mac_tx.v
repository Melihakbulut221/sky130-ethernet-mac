// Transmit side of the MAC, in the MII transmit clock domain.
// Pulls bytes ({last, data}) from the TX FIFO and emits a full frame:
// 7 bytes preamble, SFD, data, zero padding up to 60 bytes, 4 bytes FCS,
// then at least 96 bit times of inter-frame gap. Full duplex only.
`default_nettype none
module mac_tx (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       enable,

    input  wire [8:0] fifo_rdata,     // {last, data}
    input  wire       fifo_empty,
    output wire       fifo_re,

    output reg  [3:0] mii_txd,
    output reg        mii_tx_en,
    output reg        mii_tx_er,

    output reg        done_tgl        // toggles once per frame sent
);
    localparam S_IDLE = 3'd0, S_PRE = 3'd1, S_SFD = 3'd2, S_DATA = 3'd3,
               S_PAD  = 3'd4, S_FCS = 3'd5, S_IFG = 3'd6, S_ERR  = 3'd7;

    reg [2:0]  state;
    reg        drain;       // after an underrun: throw away the rest of the frame
    reg        phase;       // 0: low nibble, 1: high nibble
    reg [4:0]  cnt;
    reg [5:0]  bcnt;        // bytes sent, saturates at 63
    reg [31:0] crc;

    wire [3:0] nib = (state == S_PAD) ? 4'h0 :
                     phase            ? fifo_rdata[7:4] : fifo_rdata[3:0];
    wire [31:0] crc_n;
    crc32_nibble u_crc (.crc_in(crc), .d(nib), .crc_out(crc_n));

    assign fifo_re = (state == S_DATA && phase) | (drain & ~fifo_empty);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            state <= S_IDLE; drain <= 1'b0; phase <= 1'b0; cnt <= 5'd0; bcnt <= 6'd0;
            crc <= 32'hFFFFFFFF; mii_txd <= 4'h0; mii_tx_en <= 1'b0; mii_tx_er <= 1'b0;
            done_tgl <= 1'b0;
        end else begin
            case (state)
            S_IDLE: begin
                mii_tx_en <= 1'b0; mii_tx_er <= 1'b0; mii_txd <= 4'h0;
                if (drain) begin
                    if (!fifo_empty && fifo_rdata[8]) begin
                        drain <= 1'b0; state <= S_IFG; cnt <= 5'd0;
                    end
                end else if (!fifo_empty && enable) begin
                    state <= S_PRE; cnt <= 5'd0;
                end
            end
            S_PRE: begin
                mii_tx_en <= 1'b1; mii_txd <= 4'h5; cnt <= cnt + 5'd1;
                if (cnt == 5'd14) state <= S_SFD;
            end
            S_SFD: begin
                mii_txd <= 4'hD; state <= S_DATA;
                crc <= 32'hFFFFFFFF; bcnt <= 6'd0; phase <= 1'b0;
            end
            S_DATA: begin
                if (!phase) begin
                    if (fifo_empty) begin               // host too slow: underrun
                        state <= S_ERR; mii_tx_er <= 1'b1; cnt <= 5'd0;
                    end else begin
                        mii_txd <= nib; crc <= crc_n; phase <= 1'b1;
                    end
                end else begin
                    mii_txd <= nib; crc <= crc_n; phase <= 1'b0;
                    if (bcnt != 6'd63) bcnt <= bcnt + 6'd1;
                    cnt <= 5'd0;
                    if (fifo_rdata[8]) state <= (bcnt < 6'd59) ? S_PAD : S_FCS;
                end
            end
            S_PAD: begin
                mii_txd <= 4'h0; crc <= crc_n; phase <= ~phase;
                if (phase) begin
                    bcnt <= bcnt + 6'd1;
                    if (bcnt == 6'd59) begin state <= S_FCS; cnt <= 5'd0; end
                end
            end
            S_FCS: begin
                mii_txd <= ~crc[3:0]; crc <= {4'hF, crc[31:4]}; cnt <= cnt + 5'd1;
                if (cnt == 5'd7) begin
                    state <= S_IFG; cnt <= 5'd0; done_tgl <= ~done_tgl;
                end
            end
            S_IFG: begin
                mii_tx_en <= 1'b0; mii_tx_er <= 1'b0; mii_txd <= 4'h0;
                cnt <= cnt + 5'd1;
                if (cnt == 5'd23) state <= S_IDLE;
            end
            S_ERR: begin                                // two nibbles with TX_ER
                cnt <= cnt + 5'd1;
                if (cnt == 5'd1) begin state <= S_IDLE; drain <= 1'b1; end
            end
            endcase
        end
endmodule
`default_nettype wire
