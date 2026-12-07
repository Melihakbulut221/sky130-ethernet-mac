// Small shared blocks: CRC-32 byte step, reset synchronizer, bit synchronizer, clock mux,
// scan markers.
`default_nettype none

// One byte (LSB first on the wire) through the IEEE 802.3 CRC-32,
// reflected form, polynomial 0x04C11DB7 (0xEDB88320 reflected).
module crc32_byte (
    input  wire [31:0] crc_in,
    input  wire [7:0]  d,
    output reg  [31:0] crc_out
);
    integer i;
    always @* begin
        crc_out = crc_in;
        for (i = 0; i < 8; i = i + 1)
            crc_out = (crc_out >> 1) ^ ((crc_out[0] ^ d[i]) ? 32'hEDB88320 : 32'h0);
    end
endmodule

// Asynchronous assert, synchronous release. In test mode the reset pin drives the
// domain directly, so that scan patterns control every reset.
//
// Behind the two synchronizer stages the reset is registered once more in two flip-flops
// (library cells, so that synthesis does not merge them). Each drives its own part of the
// domain: one reset net for several hundred flip-flops all over the die needs a buffer
// tree of more than 2 ns at the slow corner, too much for the recovery check at 125 MHz.
// Both outputs are released in the same clock cycle.
module reset_sync (
    input  wire clk,
    input  wire arst_n,
    input  wire test_mode,
    output wire rst_n,
    output wire rst_b_n
);
    reg [1:0] ff;
    always @(posedge clk or negedge arst_n)
        if (!arst_n) ff <= 2'b00;
        else         ff <= {ff[0], 1'b1};
    wire qa, qb;
    (* keep *) sky130_fd_sc_hd__dfrtp_2 u_qa (.CLK(clk), .D(ff[1]), .RESET_B(arst_n), .Q(qa));
    (* keep *) sky130_fd_sc_hd__dfrtp_2 u_qb (.CLK(clk), .D(ff[1]), .RESET_B(arst_n), .Q(qb));
    assign rst_n   = test_mode ? arst_n : qa;
    assign rst_b_n = test_mode ? arst_n : qb;
endmodule

// Two-flop synchronizer for a single level signal.
module sync2 (
    input  wire clk,
    input  wire rst_n,
    input  wire d,
    output wire q
);
    reg [1:0] ff;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) ff <= 2'b00;
        else        ff <= {ff[0], d};
    assign q = ff[1];
endmodule

// Toggle in the source domain -> one-cycle pulse in the destination domain.
module toggle_sync (
    input  wire clk,
    input  wire rst_n,
    input  wire tgl,
    output wire pulse
);
    reg [2:0] ff;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) ff <= 3'b000;
        else        ff <= {ff[1:0], tgl};
    assign pulse = ff[2] ^ ff[1];
endmodule

// Clock multiplexer as one library cell, so that the clocks have a single, named meeting
// point for the timing constraints. The select input must only change while both domains
// are held in reset or idle; simulation uses tb/cells_stub.v.
module clk_mux2 (
    input  wire a,      // sel = 0
    input  wire b,      // sel = 1
    input  wire sel,
    output wire x
);
    (* keep *) sky130_fd_sc_hd__mux2_4 u_mux (.A0(a), .A1(b), .S(sel), .X(x));
endmodule

// Marker for the scan insertion step of the flow (flow/librelane_plugin_eth). The step
// looks for these instances by name and wires the scan chains to them:
//   u_scan_se       X drives the scan-enable pin of every flip-flop
//   u_scan_ck_<n>   A is the clock net of chain <n> (the marker itself is removed)
//   u_scan_si_<n>   X feeds the first flip-flop of chain <n>
//   u_scan_so_<n>   A is rewired to the last flip-flop of chain <n>
// A library buffer is used so that synthesis keeps it; simulation uses tb/cells_stub.v.
module scan_hook (
    input  wire a,
    output wire x
);
    (* keep *) sky130_fd_sc_hd__buf_2 u_buf (.A(a), .X(x));
endmodule

// Input stage of the receive pins.
//
// GMII gives the receiver a window from 2.0 ns before to 0 ns after the rising edge of
// RX_CLK, at the pins. After clock uncertainty, setup and hold time about 1.3 ns of it are
// left, and the sampling point has to stay inside over process, voltage and temperature,
// where every gate delay changes by a factor of three between the fast and the slow corner.
// So the sampling flip-flops (stage a) get a clock path that is as short as possible, three
// buffers from the pin, and the data is delayed by a little more than that: a chain of DLY
// cells per pin, of the same buffer cell the clock tree is built from, so that data and clock
// move together. Delay gates do not follow closely enough (factor 3.4 against 2.4).
// The clock tree synthesis would pad the clock of stage a until it is as long as the tree of
// the receive domain behind u_ckbuf; the flow takes that padding out again
// (flow/librelane_plugin_eth/remove_delaybufs.py).
// A second stage on the falling edge (q) passes the samples on; whatever takes q must be a
// flip-flop without logic in front, the path has half a period.
// These twenty flip-flops are not on a scan chain (the scan step only takes the flip-flops
// on the buffered clock). Their reset is the raw reset pin: they sample the pins again in
// every cycle, so how they come out of reset does not matter.
module rx_io #(
    parameter DLY = 8
) (
    input  wire       pin_clk,      // RX_CLK straight from the pin
    input  wire       arst_n,
    input  wire [7:0] rxd,
    input  wire       rx_dv,
    input  wire       rx_er,
    output wire       clk,          // clock for the rest of the receive domain
    output reg  [7:0] q_rxd,
    output reg        q_dv,
    output reg        q_er
);
    wire [9:0] din = {rx_er, rx_dv, rxd};
    wire [9:0] dly;
    genvar i, j;
    generate
        for (i = 0; i < 10; i = i + 1) begin : g_dly
            wire [DLY:0] c;
            assign c[0] = din[i];
            for (j = 0; j < DLY; j = j + 1) begin : g_st
                (* keep *) sky130_fd_sc_hd__clkbuf_16 u_d (.A(c[j]), .X(c[j+1]));
            end
            assign dly[i] = c[DLY];
        end
    endgenerate

    reg [9:0] a;
    always @(posedge pin_clk or negedge arst_n)
        if (!arst_n) a <= 10'd0;
        else         a <= dly;
    always @(negedge pin_clk or negedge arst_n)
        if (!arst_n) {q_er, q_dv, q_rxd} <= 10'd0;
        else         {q_er, q_dv, q_rxd} <= a;

    (* keep *) sky130_fd_sc_hd__clkbuf_16 u_ckbuf (.A(pin_clk), .X(clk));
endmodule

// Output stage of an SRAM macro: one multiplexer cell on each data output. It buffers the
// output (the outputs of the memory are weak, the timing library allows 28 fF) and, in test
// mode, replaces the memory data by four bits from scan flip-flops, so that the logic behind
// the memory can be controlled by the scan test. The flow puts these cells next to the pins
// (MANUAL_GLOBAL_PLACEMENTS in flow/config.json, written by flow/place_obuf.py); each
// instance has a plain name so that it can be listed there.
module sram_obuf (
    input  wire [31:0] a,
    input  wire [3:0]  byp,
    input  wire        sel,
    output wire [31:0] x
);
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b0 (.A0(a[0]), .A1(byp[0]), .S(sel), .X(x[0]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b1 (.A0(a[1]), .A1(byp[1]), .S(sel), .X(x[1]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b2 (.A0(a[2]), .A1(byp[2]), .S(sel), .X(x[2]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b3 (.A0(a[3]), .A1(byp[3]), .S(sel), .X(x[3]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b4 (.A0(a[4]), .A1(byp[0]), .S(sel), .X(x[4]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b5 (.A0(a[5]), .A1(byp[1]), .S(sel), .X(x[5]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b6 (.A0(a[6]), .A1(byp[2]), .S(sel), .X(x[6]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b7 (.A0(a[7]), .A1(byp[3]), .S(sel), .X(x[7]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b8 (.A0(a[8]), .A1(byp[0]), .S(sel), .X(x[8]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b9 (.A0(a[9]), .A1(byp[1]), .S(sel), .X(x[9]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b10 (.A0(a[10]), .A1(byp[2]), .S(sel), .X(x[10]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b11 (.A0(a[11]), .A1(byp[3]), .S(sel), .X(x[11]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b12 (.A0(a[12]), .A1(byp[0]), .S(sel), .X(x[12]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b13 (.A0(a[13]), .A1(byp[1]), .S(sel), .X(x[13]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b14 (.A0(a[14]), .A1(byp[2]), .S(sel), .X(x[14]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b15 (.A0(a[15]), .A1(byp[3]), .S(sel), .X(x[15]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b16 (.A0(a[16]), .A1(byp[0]), .S(sel), .X(x[16]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b17 (.A0(a[17]), .A1(byp[1]), .S(sel), .X(x[17]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b18 (.A0(a[18]), .A1(byp[2]), .S(sel), .X(x[18]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b19 (.A0(a[19]), .A1(byp[3]), .S(sel), .X(x[19]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b20 (.A0(a[20]), .A1(byp[0]), .S(sel), .X(x[20]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b21 (.A0(a[21]), .A1(byp[1]), .S(sel), .X(x[21]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b22 (.A0(a[22]), .A1(byp[2]), .S(sel), .X(x[22]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b23 (.A0(a[23]), .A1(byp[3]), .S(sel), .X(x[23]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b24 (.A0(a[24]), .A1(byp[0]), .S(sel), .X(x[24]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b25 (.A0(a[25]), .A1(byp[1]), .S(sel), .X(x[25]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b26 (.A0(a[26]), .A1(byp[2]), .S(sel), .X(x[26]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b27 (.A0(a[27]), .A1(byp[3]), .S(sel), .X(x[27]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b28 (.A0(a[28]), .A1(byp[0]), .S(sel), .X(x[28]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b29 (.A0(a[29]), .A1(byp[1]), .S(sel), .X(x[29]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b30 (.A0(a[30]), .A1(byp[2]), .S(sel), .X(x[30]));
    (* keep *) sky130_fd_sc_hd__mux2_4 u_b31 (.A0(a[31]), .A1(byp[3]), .S(sel), .X(x[31]));
endmodule

// Two-word buffer between the read side of a clock-crossing FIFO and the block that uses the
// words. Both sides speak the protocol of the FIFO (data valid while empty is low, re takes
// the word).
//
// It is there for the 125 MHz paths. The consumer decides late in the cycle whether it takes
// a word, and the FIFO may be a millimetre away. Without the buffer that decision travels to
// the FIFO and loads its output register in the same cycle. With it the late signal stays
// here (it selects what q0 gets), the request to the FIFO comes from the flag v1 alone, and
// the data crosses the distance from flip-flop to flip-flop.
module fifo_stage #(
    parameter W = 36
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [W-1:0] f_rdata,
    input  wire         f_empty,
    output wire         f_re,
    output wire [W-1:0] rdata,
    output wire         empty,
    input  wire         re
);
    reg [W-1:0] q0, q1;        // q0 is the head, q1 holds a word that arrived while q0 was taken
    reg         v0, v1;

    // v1 low means q1 is free, and then there is room whatever the consumer does
    assign f_re  = ~f_empty & ~v1;
    assign rdata = q0;
    assign empty = ~v0;
    wire   pop   = re & v0;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            v0 <= 1'b0; v1 <= 1'b0;
        end else if (pop) begin
            v0 <= v1 | f_re; v1 <= 1'b0;
        end else if (f_re) begin
            if (v0) v1 <= 1'b1; else v0 <= 1'b1;
        end

    // the data registers have no reset, they only count while their flag is high; q1 takes
    // every word from the FIFO, and v1 tells whether it was needed
    always @(posedge clk) begin
        if (f_re) q1 <= f_rdata;
        if (pop)      q0 <= v1 ? q1 : f_rdata;
        else if (!v0) q0 <= f_rdata;
    end
endmodule
`default_nettype wire
