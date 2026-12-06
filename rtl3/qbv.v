// Time-aware shaper (IEEE 802.1Qbv) for the two transmit queues: a list of up to four
// entries, each a pair of gate bits and a duration, runs in a loop on the PTP clock. A
// queue may only start a frame while its gate is open, and only if the frame, including
// preamble and inter-frame gap, ends before the current entry does (so no guard band entry
// is needed and nothing reaches into the next window).
//
// The list starts, and restarts, at every full second of the PTP clock, so the cycle time
// (the sum of the durations) should divide one second. After enabling, all gates stay open
// until the first full second.
//
// Registers (90h-AFh):
//   90     [0] enable (gates are all open while 0)  [1] the link runs at 10 Mbit/s
//          read: [7] the list is running
//   91     [1:0] number of list entries minus one
//   92,93  guard time in ns, added to the frame time (covers the hand-over to the MAC)
//   A0+4n  entry n: byte 0 = gate bits ([0] queue 0, [1] queue 1), bytes 1-3 = duration in ns
`default_nettype none
module qbv (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  addr,
    input  wire [7:0]  wdata,
    input  wire        we,
    output reg  [7:0]  rdata,        // zero when another block is addressed

    input  wire [8:0]  step,         // from the PTP clock
    input  wire        sec_tick,

    output wire        enable,
    output wire        speed10,
    output wire [1:0]  gate,
    output reg  [23:0] rem,          // ns left in the current entry
    output reg  [15:0] guard
);
    reg [1:0]  ctrl;
    reg [1:0]  last;
    reg [103:0] list;                // 4 x {duration[23:0], gates[1:0]}
    reg [1:0]  idx;
    reg        run;

    assign enable  = ctrl[0] & run;
    assign speed10 = ctrl[1];
    assign gate    = (ctrl[0] & run) ? list[26*idx +: 2] : 2'b11;

    wire [1:0]  nidx = (idx == last) ? 2'd0 : idx + 2'd1;
    wire [23:0] ndur = list[26*nidx + 2 +: 24];
    wire        sel  = (addr[7:4] == 4'h9) | (addr[7:4] == 4'hA);
    wire [1:0]  en   = addr[3:2];

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ctrl <= 2'd0; last <= 2'd0; list <= 104'd0; idx <= 2'd0; run <= 1'b0;
            rem <= 24'd0; guard <= 16'd2000; rdata <= 8'd0;
        end else begin
            if (!ctrl[0]) begin
                run <= 1'b0; idx <= 2'd0;
            end else if (sec_tick) begin
                run <= 1'b1; idx <= 2'd0; rem <= list[2 +: 24];
            end else if (!run) begin
                idx <= 2'd0;
            end else if (rem <= {15'd0, step}) begin
                idx <= nidx; rem <= ndur + rem - {15'd0, step};
            end else rem <= rem - {15'd0, step};

            if (we) begin
                case (addr)
                    8'h90: ctrl        <= wdata[1:0];
                    8'h91: last        <= wdata[1:0];
                    8'h92: guard[7:0]  <= wdata;
                    8'h93: guard[15:8] <= wdata;
                    default: ;
                endcase
                if (addr[7:4] == 4'hA) case (addr[1:0])
                    2'd0: list[26*en +: 2]       <= wdata[1:0];
                    2'd1: list[26*en + 2 +: 8]   <= wdata;
                    2'd2: list[26*en + 10 +: 8]  <= wdata;
                    default: list[26*en + 18 +: 8] <= wdata;
                endcase
            end

            rdata <= 8'd0;
            if (sel) begin
                case (addr)
                    8'h90: rdata <= {run, 5'd0, ctrl};
                    8'h91: rdata <= {6'd0, last};
                    8'h92: rdata <= guard[7:0];
                    8'h93: rdata <= guard[15:8];
                    default: ;
                endcase
                if (addr[7:4] == 4'hA) case (addr[1:0])
                    2'd0: rdata <= {6'd0, list[26*en +: 2]};
                    2'd1: rdata <= list[26*en + 2 +: 8];
                    2'd2: rdata <= list[26*en + 10 +: 8];
                    default: rdata <= list[26*en + 18 +: 8];
                endcase
            end
        end
endmodule
`default_nettype wire
