// Functional stand-ins for the library cells instantiated by name in the RTL,
// for RTL simulation without the PDK models.
module sky130_fd_sc_hd__buf_2 (input wire A, output wire X);
    assign X = A;
endmodule
module sky130_fd_sc_hd__mux2_4 (input wire A0, input wire A1, input wire S, output wire X);
    assign X = S ? A1 : A0;
endmodule
module sky130_fd_sc_hd__mux2_1 (input wire A0, input wire A1, input wire S, output wire X);
    assign X = S ? A1 : A0;
endmodule
module sky130_fd_sc_hd__clkbuf_1 (input wire A, output wire X);
    assign X = A;
endmodule
module sky130_fd_sc_hd__clkbuf_4 (input wire A, output wire X);
    assign X = A;
endmodule
module sky130_fd_sc_hd__dlygate4sd3_1 (input wire A, output wire X);
    assign X = A;
endmodule
module sky130_fd_sc_hd__buf_4 (input wire A, output wire X);
    assign X = A;
endmodule
module sky130_fd_sc_hd__clkbuf_16 (input wire A, output wire X);
    assign X = A;
endmodule
module sky130_fd_sc_hd__dfrtp_2 (input wire CLK, input wire D, input wire RESET_B, output reg Q);
    always @(posedge CLK or negedge RESET_B)
        if (!RESET_B) Q <= 1'b0;
        else          Q <= D;
endmodule
