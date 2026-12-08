// Transmit side of the MAC, in the transmit clock domain (MII TX_CLK, or the 125 MHz
// reference in gigabit mode).
//
// Frames arrive as 32-bit words {last, bytes-1, data} from the host domain. A frame is only
// handed over once it is complete in the frame buffer, so the data can not run dry in the
// middle of a frame. The MAC adds preamble, SFD, padding to 60 bytes and the FCS, keeps the
// 96-bit inter-frame gap, and reports a verdict per frame back to the host domain.
//
// Also here: PAUSE (802.3x) in both directions - it stops between frames while a received
// pause time runs, and it sends PAUSE frames itself while xoff is high - and half duplex:
// carrier deferral, collision detect, jam, truncated binary exponential backoff, up to 16
// attempts (the host domain replays the frame after a "retry" verdict).
//
// Energy Efficient Ethernet (802.3az): when there has been nothing to send for a while the
// MAC signals low power idle to the PHY (TX_EN low, TX_ER high, TXD = 01); before the next
// frame it returns to normal idle and waits for the wake time.
//
// ts_tgl toggles at the start-of-frame delimiter of a frame that asked for a timestamp.
//
// One byte takes one clock in GMII mode and two clocks (low nibble first) in MII mode.
//
// Two stages, for 125 MHz: the state machine picks the next byte (preamble, data from the
// FIFO word, padding) into a register; one byte time later the output stage runs the CRC
// over it, or replaces it by an FCS byte, and drives the pins. The pins therefore lag the
// state machine by two byte times, and the state machine waits in S_TAIL until the last
// FCS byte has left before it reports the frame as sent.
`default_nettype none
module mac_tx (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        enable,        // synchronized
    input  wire        gmii,          // 1: 8-bit GMII, 0: 4-bit MII (static while enabled)
    input  wire        half,          // half duplex (static while enabled)
    input  wire        fc_tx_en,      // may send PAUSE frames
    input  wire [47:0] mac_addr,      // source address of PAUSE frames

    input  wire        eee_en,        // static: low power idle allowed
    input  wire [7:0]  lpi_idle,      // idle time before low power idle, in 64 byte times
    input  wire [7:0]  lpi_wake,      // wake time, in 16 byte times
    output reg         lpi_active,
    output reg         ts_tgl,

    input  wire [35:0] fifo_rdata,    // {timestamp request, last, nb[1:0], data[31:0]}
    input  wire        fifo_empty,
    output wire        fifo_re,

    input  wire [15:0] pq_rdata,      // received pause times, in quanta of 512 bit times
    input  wire        pq_empty,
    output wire        pq_re,
    input  wire        xoff,          // synchronized level: our receive buffer is filling

    output reg  [2:0]  vd_wdata,      // verdict per frame, see VD_*
    output wire        vd_we,
    input  wire        vd_full,

    input  wire        col,           // synchronized
    input  wire        crs,           // synchronized
    output reg  [7:0]  txd,
    output reg         tx_en,
    output reg         tx_er
);
    localparam [2:0] VD_OK = 3'd0, VD_RETRY = 3'd1, VD_EXCESS = 3'd2, VD_LATE = 3'd3,
                     VD_UNDERRUN = 3'd4, VD_PAUSE = 3'd5;

    localparam S_IDLE = 4'd0, S_PRE = 4'd1, S_SFD = 4'd2, S_DATA = 4'd3, S_PAD = 4'd4,
               S_FCS  = 4'd5, S_JAM = 4'd6, S_ERR = 4'd7, S_FLUSH = 4'd8, S_LPI = 4'd9, S_WAKE = 4'd10,
               S_TAIL = 4'd11;

    // what the output stage sends
    localparam K_IDLE = 3'd0, K_RAW = 3'd1, K_SFD = 3'd2, K_DATA = 3'd3, K_FCS = 3'd4, K_ERR = 3'd5,
               K_LPI = 3'd6;

    reg [3:0]  state;
    reg [2:0]  q_kind;         // output stage: kind of the byte going to the pins
    reg [7:0]  q_byte;
    reg        q_ts;           // that frame asked for a timestamp
    reg        phase;          // MII: 0 low nibble, 1 high nibble
    wire       adv = gmii | phase;

    reg        src_pause;      // the frame being sent is a PAUSE frame
    reg [2:0]  cnt;            // preamble / FCS / jam byte counter
    reg [4:0]  bidx;           // byte index inside a PAUSE frame
    reg [1:0]  bi;             // byte index inside the FIFO word
    reg [5:0]  dcnt;           // data bytes sent, saturates at 60
    reg [6:0]  txcnt;          // bytes since the start of the preamble, saturates at 127
    reg [31:0] crc;
    reg [3:0]  ifg;            // byte times since the line went idle, saturates at 11
    reg        tail_popped;    // the last word of the current frame has left the FIFO
    reg        col_seen;
    reg [4:0]  attempts;
    reg        late;
    reg [2:0]  flush_vd;
    reg        vd_pend;

    reg [5:0]  presc;          // 64 byte times = one slot time = one pause quantum
    reg        slot_tick;      // a slot time has ended (registered, one clock late)
    reg        slot_tick2;     // the clock after slot_tick
    reg        b_bor, p_bor;   // borrow from the low half of bo_cnt / pause_cnt
    reg        tmr_idle;       // neither a pause time nor a backoff is running
    reg [9:0]  bo_cnt;         // backoff, in slot times
    reg [15:0] pause_cnt;      // received pause time left
    reg        xoff_sent;
    reg [14:0] rf_cnt;         // quanta since our last XOFF frame
    reg [15:0] pq_val;
    reg [15:0] lfsr;
    reg [7:0]  idle_slots;     // slot times without anything to send
    reg [11:0] wake_cnt;       // byte times since leaving low power idle

    // ---------------- byte to send ----------------
    wire [31:0] fdata = fifo_rdata[31:0];
    wire [1:0]  fnb   = fifo_rdata[33:32];
    wire        flast = fifo_rdata[34];
    wire [7:0]  fbyte = fdata[8*bi +: 8];

    reg [7:0] pbyte;
    always @* case (bidx)
        5'd0:  pbyte = 8'h01;   5'd1:  pbyte = 8'h80;   5'd2:  pbyte = 8'hC2;
        5'd3:  pbyte = 8'h00;   5'd4:  pbyte = 8'h00;   5'd5:  pbyte = 8'h01;
        5'd6:  pbyte = mac_addr[47:40];  5'd7:  pbyte = mac_addr[39:32];
        5'd8:  pbyte = mac_addr[31:24];  5'd9:  pbyte = mac_addr[23:16];
        5'd10: pbyte = mac_addr[15:8];   5'd11: pbyte = mac_addr[7:0];
        5'd12: pbyte = 8'h88;   5'd13: pbyte = 8'h08;
        5'd14: pbyte = 8'h00;   5'd15: pbyte = 8'h01;
        5'd16: pbyte = pq_val[15:8];
        default: pbyte = pq_val[7:0];
    endcase

    wire [7:0] dbyte = src_pause ? pbyte : fbyte;
    wire       collide;        // a collision is being acted on (defined with the handshakes)
    reg  [7:0] byte_now;
    reg  [2:0] kind_now;
    always @* case (state)
        S_PRE:   begin byte_now = 8'h55; kind_now = K_RAW;  end
        S_SFD:   begin byte_now = 8'hD5; kind_now = K_SFD;  end
        S_DATA:  begin byte_now = dbyte; kind_now = K_DATA; end
        S_PAD:   begin byte_now = 8'h00; kind_now = K_DATA; end
        S_FCS:   begin byte_now = 8'h00; kind_now = K_FCS;  end
        S_JAM:   begin byte_now = 8'h55; kind_now = K_RAW;  end
        S_ERR:   begin byte_now = 8'h00; kind_now = K_ERR;  end
        S_LPI:   begin byte_now = 8'h01; kind_now = K_LPI;  end
        // idle follows the FCS, unless a collision is seen just now: then the jam starts here
        S_TAIL:  begin byte_now = 8'h55; kind_now = collide ? K_RAW : K_IDLE; end
        default: begin byte_now = 8'h00; kind_now = K_IDLE; end
    endcase

    // output stage
    wire [31:0] crc_n;
    crc32_byte u_crc (.crc_in(crc), .d(q_byte), .crc_out(crc_n));
    wire [7:0]  out_byte = (q_kind == K_FCS) ? ~crc[7:0] : q_byte;

    // ---------------- FIFO handshakes ----------------
    wire data_take = (state == S_DATA) & adv & ~src_pause & ~fifo_empty;
    wire word_end  = data_take & (bi == fnb);
    wire flush_pop = (state == S_FLUSH) & ~tail_popped & ~fifo_empty;
    assign fifo_re = word_end | flush_pop;
    assign pq_re   = ~pq_empty;
    assign vd_we   = vd_pend & ~vd_full;

    wire body     = (state == S_DATA) | (state == S_PAD) | (state == S_FCS) | (state == S_TAIL);
    wire sending  = (state == S_PRE) | (state == S_SFD) | body;
    wire want_pause = enable & fc_tx_en & ~half
                    & ((xoff & (~xoff_sent | rf_cnt[14])) | (~xoff & xoff_sent));
    // the state returns to S_IDLE when the pins go idle and leaves it three byte times
    // before TX_EN rises, so 9 here gives a gap of exactly 12 byte times (96 bit times)
    wire ifg_ok   = (ifg == 4'd9);
    // a collision during the preamble is acted on after the SFD (802.3 4.2.3.2.4)
    //
    // In S_TAIL the state machine is done with the frame while its last byte is still on the
    // way to the pins, and idle would follow. A collision seen there must still get its jam
    // directly behind the frame, with TX_EN staying high:
    //  * seen in the first byte time of S_TAIL: the byte behind the FCS in the output stage
    //    becomes the first jam byte (kind_now above);
    //  * seen in the first clock of the second byte time, with the last nibble on the pins:
    //    the output stage holds idle already, so the pins are forced to the jam pattern for
    //    two clocks (jam_pin) until the jam bytes of the state machine arrive;
    //  * seen in the last clock: the pins are idle, the frame is over and counts as sent.
    // In every case the jam is 32 bits long.
    wire tail_last = (state == S_TAIL) & (cnt == 3'd1);
    wire col_live  = col & ~(tail_last & phase);
    assign collide = half & (col_seen | col_live) & body;
    wire jam_pin   = half & (col_seen | col_live) & tail_last;
    wire go_pause = ifg_ok & want_pause;
    wire work     = ~fifo_empty | want_pause;
    reg  lpi_due;              // the line has been idle for the programmed time (registered)
    reg  wake_done;            // the wake time is over (registered, one byte time late)
    wire go_lpi   = eee_en & ~half & enable & ~work & lpi_due;
    wire go_data  = ifg_ok & ~want_pause & enable & ~fifo_empty & tmr_idle & ~(half & crs);

    wire [4:0] att_n = attempts + 5'd1;
    reg  [9:0] bo_mask;
    always @* case (att_n)
        5'd1: bo_mask = 10'h001;  5'd2: bo_mask = 10'h003;  5'd3: bo_mask = 10'h007;
        5'd4: bo_mask = 10'h00F;  5'd5: bo_mask = 10'h01F;  5'd6: bo_mask = 10'h03F;
        5'd7: bo_mask = 10'h07F;  5'd8: bo_mask = 10'h0FF;  5'd9: bo_mask = 10'h1FF;
        default: bo_mask = 10'h3FF;
    endcase

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            state <= S_IDLE; phase <= 1'b0; src_pause <= 1'b0; cnt <= 3'd0; bidx <= 5'd0;
            bi <= 2'd0; dcnt <= 6'd0; txcnt <= 7'd0; crc <= 32'hFFFFFFFF; ifg <= 4'd0;
            tail_popped <= 1'b0; col_seen <= 1'b0; attempts <= 5'd0; late <= 1'b0;
            flush_vd <= VD_OK; vd_pend <= 1'b0; vd_wdata <= VD_OK;
            presc <= 6'd0; bo_cnt <= 10'd0; pause_cnt <= 16'd0; xoff_sent <= 1'b0;
            rf_cnt <= 15'd0; pq_val <= 16'd0; lfsr <= 16'hACE1;
            txd <= 8'h00; tx_en <= 1'b0; tx_er <= 1'b0;
            q_kind <= K_IDLE; q_byte <= 8'h00; slot_tick <= 1'b0; tmr_idle <= 1'b0; slot_tick2 <= 1'b0; b_bor <= 1'b0; p_bor <= 1'b0;
            idle_slots <= 8'd0; wake_cnt <= 12'd0; lpi_active <= 1'b0; ts_tgl <= 1'b0; q_ts <= 1'b0;
            lpi_due <= 1'b0; wake_done <= 1'b0;
        end else begin
            lpi_due <= (idle_slots >= lpi_idle) & (lpi_idle != 8'd0);
            lpi_active <= (q_kind == K_LPI);
            if (state != S_IDLE || work)                    idle_slots <= 8'd0;
            else if (slot_tick && idle_slots != 8'hFF)      idle_slots <= idle_slots + 8'd1;
            phase <= gmii ? 1'b0 : ~phase;
            lfsr  <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            if (vd_we) vd_pend <= 1'b0;

            // timers in units of 64 byte times. The two down counters are decremented in two
            // steps, the low half with slot_tick and the high half one clock later if the low
            // half borrowed: a 16-bit decrement in one step does not fit into the 8 ns cycle at
            // the slow corner. A counter that is not zero stays not zero between the steps.
            // slot_tick and slot_tick2 are never high together, so the two steps are written
            // as separate statements: the high half must not wait for the zero compare.
            if (adv) presc <= presc + 6'd1;
            slot_tick  <= adv & (presc == 6'd63);
            slot_tick2 <= slot_tick;
            tmr_idle  <= (pause_cnt == 16'd0) & (bo_cnt == 10'd0);
            if (slot_tick && bo_cnt != 10'd0)
                {b_bor, bo_cnt[4:0]} <= {1'b0, bo_cnt[4:0]} - 6'd1;
            if (slot_tick2) begin
                b_bor <= 1'b0;
                if (b_bor) bo_cnt[9:5] <= bo_cnt[9:5] - 5'd1;
            end
            if (slot_tick && pause_cnt != 16'd0)
                {p_bor, pause_cnt[7:0]} <= {1'b0, pause_cnt[7:0]} - 9'd1;
            if (slot_tick2) begin
                p_bor <= 1'b0;
                if (p_bor) pause_cnt[15:8] <= pause_cnt[15:8] - 8'd1;
            end
            if (slot_tick && !rf_cnt[14])        rf_cnt    <= rf_cnt + 15'd1;
            if (!pq_empty) begin pause_cnt <= pq_rdata; p_bor <= 1'b0; end

            // output stage: CRC and pins, one byte time behind the state machine
            tx_en <= ((q_kind != K_IDLE) & (q_kind != K_LPI)) | jam_pin;
            tx_er <= (q_kind == K_ERR) | (q_kind == K_LPI);
            txd   <= jam_pin ? (gmii ? 8'h55 : 8'h05)
                   : (q_kind == K_LPI) ? 8'h01
                   : gmii ? out_byte : {4'h0, phase ? out_byte[7:4] : out_byte[3:0]};
            if (adv) begin
                q_kind <= kind_now; q_byte <= byte_now;
                q_ts   <= ~src_pause & fifo_rdata[35];
                if (q_kind == K_SFD && q_ts) ts_tgl <= ~ts_tgl;
                case (q_kind)
                    K_SFD:  crc <= 32'hFFFFFFFF;
                    K_DATA: crc <= crc_n;
                    K_FCS:  crc <= {8'hFF, crc[31:8]};
                    default: ;
                endcase
            end

            if (half && col_live && sending) col_seen <= 1'b1;
            if (fifo_re && flast)       tail_popped <= 1'b1;

            if (adv) begin
                // inter-frame gap: counts while the line is quiet
                if (state != S_IDLE || (half && crs)) ifg <= 4'd0;
                else if (!ifg_ok)                     ifg <= ifg + 4'd1;
                if (state != S_IDLE && txcnt != 7'd127) txcnt <= txcnt + 7'd1;

                if (collide) begin
                    // jam, then drop the rest of the frame; later than one slot time it is fatal.
                    // Four jam bytes come from S_JAM; out of S_TAIL one of them is already in
                    // the output stage, and one more was forced on the pins if cnt is 1
                    state <= S_JAM; cnt <= (state == S_TAIL) ? cnt + 3'd1 : 3'd0;
                    late <= (txcnt >= 7'd66);
                end else case (state)
                S_IDLE: begin
                    cnt <= 3'd0; bidx <= 5'd0; bi <= 2'd0; dcnt <= 6'd0; txcnt <= 7'd0;
                    col_seen <= 1'b0; late <= 1'b0;
                    if (go_pause) begin
                        src_pause <= 1'b1; state <= S_PRE;
                        pq_val <= xoff ? 16'hFFFF : 16'h0000; xoff_sent <= xoff; rf_cnt <= 15'd0;
                    end else if (go_data) begin
                        src_pause <= 1'b0; tail_popped <= 1'b0; state <= S_PRE;
                    end else if (go_lpi) state <= S_LPI;
                end
                S_LPI: begin
                    wake_cnt <= 12'd0; wake_done <= 1'b0;
                    if (work || !eee_en || !enable) state <= S_WAKE;
                end
                S_WAKE: begin
                    wake_cnt  <= wake_cnt + 12'd1;
                    wake_done <= (wake_cnt[11:4] >= lpi_wake);
                    if (wake_done) state <= S_IDLE;
                end
                S_PRE: begin
                    cnt <= cnt + 3'd1;
                    if (cnt == 3'd6) state <= S_SFD;
                end
                S_SFD: begin
                    cnt <= 3'd0; state <= S_DATA;
                end
                S_DATA: begin
                    if (!src_pause && fifo_empty) begin
                        state <= S_ERR;                         // should not happen
                    end else begin
                        if (dcnt != 6'd60) dcnt <= dcnt + 6'd1;
                        if (src_pause) begin
                            bidx <= bidx + 5'd1;
                            if (bidx == 5'd17) state <= S_PAD;
                        end else if (bi == fnb) begin
                            bi <= 2'd0;
                            if (flast) state <= (dcnt < 6'd59) ? S_PAD : S_FCS;
                        end else bi <= bi + 2'd1;
                    end
                end
                S_PAD: begin
                    dcnt <= dcnt + 6'd1;
                    if (dcnt == 6'd59) state <= S_FCS;
                end
                S_FCS: begin
                    cnt <= cnt + 3'd1;
                    if (cnt == 3'd3) begin state <= S_TAIL; cnt <= 3'd0; end
                end
                S_TAIL: begin
                    // the last two bytes are on their way to the pins; a collision still counts
                    cnt <= cnt + 3'd1;
                    if (cnt == 3'd1) begin
                        state <= S_IDLE; attempts <= 5'd0;
                        vd_pend <= 1'b1; vd_wdata <= src_pause ? VD_PAUSE : VD_OK;
                    end
                end
                S_JAM: begin
                    cnt <= cnt + 3'd1;
                    if (cnt == 3'd3) begin
                        state <= S_FLUSH;
                        if (late) begin
                            flush_vd <= VD_LATE; attempts <= 5'd0;
                        end else if (attempts == 5'd15) begin
                            flush_vd <= VD_EXCESS; attempts <= 5'd0;
                        end else begin
                            flush_vd <= VD_RETRY; attempts <= att_n;
                            bo_cnt <= lfsr[9:0] & bo_mask; presc <= 6'd0; b_bor <= 1'b0;
                        end
                    end
                end
                S_ERR: begin
                    flush_vd <= VD_UNDERRUN; attempts <= 5'd0; state <= S_FLUSH;
                end
                S_FLUSH: begin
                    // drop what is left of the frame, then tell the host domain
                    if (src_pause || tail_popped) begin
                        state <= S_IDLE;
                        if (!src_pause) begin vd_pend <= 1'b1; vd_wdata <= flush_vd; end
                    end
                end
                default: state <= S_IDLE;
                endcase
            end
        end
endmodule
`default_nettype wire
