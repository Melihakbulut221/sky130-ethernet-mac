// IEEE 1588 clock and frame timestamps, in the host clock domain.
//
// The clock counts seconds and nanoseconds. Every host clock cycle it advances by the
// addend, an 8.24 fixed point number of nanoseconds (20.0 at 50 MHz); changing the addend
// trims the rate in steps of 2^-24 ns per cycle, about 3 parts per billion at 50 MHz.
// A timestamp is the clock value when the start-of-frame delimiter passes the MII/GMII pins,
// seen through a synchronizer (constant delay plus up to one host clock cycle of jitter).
//
// Receive: every frame is stamped; the stamp of a PTP event message (EtherType 0x88F7,
// message type 0 to 7) that the MAC accepted is kept together with its sequence number.
// Transmit: the stamp of a frame sent with the timestamp request is kept when the frame
// has gone out without error. Each register holds its value until status is cleared.
//
// Registers (60h-8Fh):
//   60-63  seconds, 64-67 nanoseconds: write = value for "set", read = value of "capture"
//   68-6B  addend, least significant byte first; the new value takes effect as a whole
//          when 6B is written (68-6A read back what was written)
//   6C     command: [0] capture the clock into 60-67  [1] set the clock from 60-67
//   6D     status, write 1 to clear: [0] receive timestamp valid  [1] transmit timestamp valid
//   70-73  receive timestamp seconds, 74-77 nanoseconds, 78-79 sequence number, 7A message type
//   80-83  transmit timestamp seconds, 84-87 nanoseconds
`default_nettype none
module ptp (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  addr,
    input  wire [7:0]  wdata,
    input  wire        we,
    output reg  [7:0]  rdata,        // zero when another block is addressed

    input  wire        rx_sfd,       // pulse: a frame starts on the receive pins
    input  wire        rx_fin,       // pulse: that frame has been accepted or dropped
    input  wire        rx_keep,      // with rx_fin: accepted PTP event message
    input  wire [15:0] rx_seq,
    input  wire [3:0]  rx_msg,
    input  wire        tx_sfd,       // pulse: a frame with timestamp request starts on the pins
    input  wire        tx_vd,        // pulse: the MAC reports the end of a frame
    input  wire        tx_vd_ok,

    output reg  [31:0] sec,
    output reg  [29:0] ns,
    output reg  [8:0]  step,         // nanoseconds added in this cycle
    output wire        sec_tick,     // the seconds counter advances in this cycle
    output reg         pps,          // high for the first 100 ms of every second
    output wire        ev_ts         // pulse: a timestamp has been stored
);
    localparam [29:0] BILLION = 30'd1_000_000_000;

    reg [31:0] addend;
    reg [23:0] addend_w;             // low three bytes as written, waiting for the top byte
    reg [23:0] sub;
    reg [31:0] w_sec, c_sec;
    reg [29:0] w_ns, c_ns;
    reg        do_set, do_cap;

    // The carry out of the sub-nanosecond accumulator joins the nanoseconds one cycle after
    // it was formed (step is a register): the 24-bit addition, the 31-bit addition, the
    // compare with one second and the increment of the seconds in a row did not leave any
    // margin in the 20 ns cycle at the slow corner. The clock runs at the same rate; a carry
    // is counted 20 ns later than it would be.
    wire [24:0] sub_n  = {1'b0, sub} + {1'b0, addend[23:0]};
    wire [30:0] ns_n   = {1'b0, ns} + {22'd0, step};
    wire        wrap   = (ns_n >= {1'b0, BILLION});
    assign      sec_tick = wrap & ~do_set;

    // receive: two stamps can be on the way (one frame ending, the next one starting)
    reg [61:0] rx_c0, rx_c1;
    reg        rx_w, rx_r;
    reg [1:0]  rx_n;                 // stamps waiting for their frame to end
    reg [61:0] tx_c;
    reg        tx_pend;
    reg [61:0] rx_ts, tx_ts;
    reg [15:0] rx_ts_seq;
    reg [3:0]  rx_ts_msg;
    reg        rx_valid, tx_valid;

    wire fin_ok   = rx_fin & (rx_n != 2'd0);
    wire sfd_ok   = rx_sfd & ((rx_n != 2'd2) | fin_ok);
    wire rx_store = fin_ok & rx_keep & ~rx_valid;
    wire tx_store = tx_vd & tx_pend & tx_vd_ok & ~tx_valid;
    assign ev_ts  = rx_store | tx_store;

    wire sel = (addr[7:4] == 4'h6) | (addr[7:4] == 4'h7) | (addr[7:4] == 4'h8);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            sec <= 32'd0; ns <= 30'd0; sub <= 24'd0; addend <= {8'd20, 24'd0}; pps <= 1'b0;
            addend_w <= 24'd0; step <= 9'd20;
            w_sec <= 32'd0; w_ns <= 30'd0; c_sec <= 32'd0; c_ns <= 30'd0; do_set <= 1'b0; do_cap <= 1'b0;
            rx_c0 <= 62'd0; rx_c1 <= 62'd0; rx_w <= 1'b0; rx_r <= 1'b0; rx_n <= 2'd0; tx_c <= 62'd0; tx_pend <= 1'b0;
            rx_ts <= 62'd0; tx_ts <= 62'd0; rx_ts_seq <= 16'd0; rx_ts_msg <= 4'd0;
            rx_valid <= 1'b0; tx_valid <= 1'b0; rdata <= 8'd0;
        end else begin
            // the clock
            sub  <= sub_n[23:0];
            step <= {1'b0, addend[31:24]} + {8'd0, sub_n[24]};
            if (do_set) begin
                sec <= w_sec; ns <= w_ns;
            end else if (wrap) begin
                sec <= sec + 32'd1; ns <= ns_n[29:0] - BILLION;
            end else ns <= ns_n[29:0];
            pps <= (ns < 30'd100_000_000);
            do_set <= 1'b0; do_cap <= 1'b0;
            if (do_cap) begin c_sec <= sec; c_ns <= ns; end

            // timestamps
            rx_n <= rx_n + {1'b0, sfd_ok} - {1'b0, fin_ok};
            if (sfd_ok) begin
                if (rx_w) rx_c1 <= {sec, ns}; else rx_c0 <= {sec, ns};
                rx_w <= ~rx_w;
            end
            if (fin_ok) begin
                rx_r <= ~rx_r;
                if (rx_store) begin
                    rx_ts <= rx_r ? rx_c1 : rx_c0; rx_ts_seq <= rx_seq; rx_ts_msg <= rx_msg; rx_valid <= 1'b1;
                end
            end
            if (tx_sfd) begin tx_c <= {sec, ns}; tx_pend <= 1'b1; end
            if (tx_vd) begin
                tx_pend <= 1'b0;
                if (tx_store) begin tx_ts <= tx_c; tx_valid <= 1'b1; end
            end

            // registers
            if (we) case (addr)
                8'h60: w_sec[7:0]    <= wdata;   8'h61: w_sec[15:8]  <= wdata;
                8'h62: w_sec[23:16]  <= wdata;   8'h63: w_sec[31:24] <= wdata;
                8'h64: w_ns[7:0]     <= wdata;   8'h65: w_ns[15:8]   <= wdata;
                8'h66: w_ns[23:16]   <= wdata;   8'h67: w_ns[29:24]  <= wdata[5:0];
                8'h68: addend_w[7:0]   <= wdata; 8'h69: addend_w[15:8] <= wdata;
                8'h6A: addend_w[23:16] <= wdata; 8'h6B: addend <= {wdata, addend_w};
                8'h6C: begin do_cap <= wdata[0]; do_set <= wdata[1]; end
                8'h6D: begin
                    if (wdata[0] && !rx_store) rx_valid <= 1'b0;
                    if (wdata[1] && !tx_store) tx_valid <= 1'b0;
                end
                default: ;
            endcase

            rdata <= 8'd0;
            if (sel) case (addr)
                8'h60: rdata <= c_sec[7:0];      8'h61: rdata <= c_sec[15:8];
                8'h62: rdata <= c_sec[23:16];    8'h63: rdata <= c_sec[31:24];
                8'h64: rdata <= c_ns[7:0];       8'h65: rdata <= c_ns[15:8];
                8'h66: rdata <= c_ns[23:16];     8'h67: rdata <= {2'd0, c_ns[29:24]};
                8'h68: rdata <= addend_w[7:0];   8'h69: rdata <= addend_w[15:8];
                8'h6A: rdata <= addend_w[23:16]; 8'h6B: rdata <= addend[31:24];
                8'h6D: rdata <= {6'd0, tx_valid, rx_valid};
                8'h70: rdata <= rx_ts[37:30];    8'h71: rdata <= rx_ts[45:38];
                8'h72: rdata <= rx_ts[53:46];    8'h73: rdata <= rx_ts[61:54];
                8'h74: rdata <= rx_ts[7:0];      8'h75: rdata <= rx_ts[15:8];
                8'h76: rdata <= rx_ts[23:16];    8'h77: rdata <= {2'd0, rx_ts[29:24]};
                8'h78: rdata <= rx_ts_seq[7:0];  8'h79: rdata <= rx_ts_seq[15:8];
                8'h7A: rdata <= {4'd0, rx_ts_msg};
                8'h80: rdata <= tx_ts[37:30];    8'h81: rdata <= tx_ts[45:38];
                8'h82: rdata <= tx_ts[53:46];    8'h83: rdata <= tx_ts[61:54];
                8'h84: rdata <= tx_ts[7:0];      8'h85: rdata <= tx_ts[15:8];
                8'h86: rdata <= tx_ts[23:16];    8'h87: rdata <= {2'd0, tx_ts[29:24]};
                default: ;
            endcase
        end
endmodule
`default_nettype wire
