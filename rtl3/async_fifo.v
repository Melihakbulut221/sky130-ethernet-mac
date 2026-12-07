// Dual-clock FIFO with Gray-coded pointers (Cummings style), flip-flop storage.
// First-word fall-through: rdata is valid whenever rempty is low.
// The word at the head is copied into an output register, so the reader sees flip-flop
// outputs and not the storage multiplexer; the FIFO holds one word more than 2^AW.
`default_nettype none
module async_fifo #(
    parameter W  = 9,
    parameter AW = 4
) (
    input  wire         wclk,
    input  wire         wrst_n,
    input  wire         winc,
    input  wire [W-1:0] wdata,
    output reg          wfull,

    input  wire         rclk,
    input  wire         rrst_n,
    input  wire         rinc,
    output reg  [W-1:0] rdata,
    output reg          rempty
);
    reg [W-1:0] mem [0:(1<<AW)-1];

    reg [AW:0] wbin, wgray, rbin, rgray;
    reg [AW:0] wq1_rgray, wq2_rgray;   // read pointer seen from the write side
    reg [AW:0] rq1_wgray, rq2_wgray;   // write pointer seen from the read side

    // ---------------- write side ----------------
    wire          wr_en   = winc & ~wfull;
    wire [AW:0]   wbin_n  = wbin + {{AW{1'b0}}, wr_en};
    wire [AW:0]   wgray_n = (wbin_n >> 1) ^ wbin_n;
    wire          wfull_n = (wgray_n == {~wq2_rgray[AW:AW-1], wq2_rgray[AW-2:0]});

    always @(posedge wclk or negedge wrst_n)
        if (!wrst_n) begin
            wbin <= 0; wgray <= 0; wfull <= 1'b0;
            wq1_rgray <= 0; wq2_rgray <= 0;
        end else begin
            wbin <= wbin_n; wgray <= wgray_n; wfull <= wfull_n;
            wq1_rgray <= rgray; wq2_rgray <= wq1_rgray;
        end

    always @(posedge wclk)
        if (wr_en) mem[wbin[AW-1:0]] <= wdata;

    // ---------------- read side ----------------
    reg           iempty;                      // nothing in the storage for the reader
    wire          load     = ~iempty & (rempty | rinc);   // move the head word to the output
    // rinc comes late in the cycle (in the MAC it depends on the byte counter), so both
    // outcomes are worked out from flip-flops and load only selects between them
    wire [AW:0]   rbin_p1  = rbin + {{AW{1'b0}}, 1'b1};
    wire [AW:0]   rgray_p1 = (rbin_p1 >> 1) ^ rbin_p1;
    wire          e_stay   = (rgray    == rq2_wgray);
    wire          e_adv    = (rgray_p1 == rq2_wgray);
    // The selection is made by multiplexer cells that are instantiated here: left to itself,
    // synthesis folds load back into the comparison, and the late signal has five gates in
    // front of the flip-flop again.
    wire [AW:0]   rbin_n, rgray_n;
    wire          iempty_n;
    genvar g;
    generate for (g = 0; g <= AW; g = g + 1) begin : g_sel
        (* keep *) sky130_fd_sc_hd__mux2_1 u_bin  (.A0(rbin[g]),  .A1(rbin_p1[g]),  .S(load), .X(rbin_n[g]));
        (* keep *) sky130_fd_sc_hd__mux2_1 u_gray (.A0(rgray[g]), .A1(rgray_p1[g]), .S(load), .X(rgray_n[g]));
    end endgenerate
    (* keep *) sky130_fd_sc_hd__mux2_1 u_empty (.A0(e_stay), .A1(e_adv), .S(load), .X(iempty_n));

    always @(posedge rclk or negedge rrst_n)
        if (!rrst_n) begin
            rbin <= 0; rgray <= 0; iempty <= 1'b1; rempty <= 1'b1;
            rq1_wgray <= 0; rq2_wgray <= 0;
        end else begin
            rbin <= rbin_n; rgray <= rgray_n; iempty <= iempty_n;
            rq1_wgray <= wgray; rq2_wgray <= rq1_wgray;
            if (load)      rempty <= 1'b0;
            else if (rinc) rempty <= 1'b1;
        end

    // the output register has no reset (it is only valid while rempty is low), which keeps
    // these W flip-flops off the reset net of the read side
    always @(posedge rclk)
        if (load) rdata <= mem[rbin[AW-1:0]];
endmodule
`default_nettype wire
