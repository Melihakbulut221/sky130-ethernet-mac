// Scan chain test on the gate-level netlist (run after the flow, see scripts/gl_sim.sh).
// For each of the three chains:
//   1. reset in test mode, then shift the chain out: every flip-flop with a reset must
//      show its reset value, in the recorded chain order;
//   2. flush: the pattern shifted in during step 1 must come out unchanged after
//      one chain length, which exercises every scan link.
// Vectors come from scripts/scan_vectors.py (prefix scan3).
`timescale 1ns/1ps
module tb_scan3;
    reg clk = 0, tx_clk = 0, rx_clk = 0, rst_n = 0;
    always #10 clk    = ~clk;
    always #20 tx_clk = ~tx_clk;
    always #20 rx_clk = ~rx_clk;

    reg  [7:0]  cfg_wdata = 0;
    reg         scan_en = 0, test_mode = 1;
    wire [31:0] rx_data;

    eth_mac_top dut (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(32'h0), .s_axis_tkeep(4'h0), .s_axis_tlast(1'b0), .s_axis_tvalid(1'b0),
        .s_axis_tready(), .s_axis_tuser(3'b000),
        .m_axis_tdata(rx_data), .m_axis_tkeep(), .m_axis_tlast(), .m_axis_tvalid(),
        .m_axis_tready(1'b0), .m_axis_tuser(),
        .paddr(8'h00), .psel(1'b0), .penable(1'b0), .pwrite(1'b0), .pwdata(cfg_wdata),
        .prdata(), .pready(), .irq(), .pps(),
        .gmii_tx_clk(tx_clk), .clk125(1'b0), .gmii_gtx_clk(),
        .gmii_txd(), .gmii_tx_en(), .gmii_tx_er(),
        .gmii_rx_clk(rx_clk), .gmii_rxd(8'h00), .gmii_rx_dv(1'b0), .gmii_rx_er(1'b0),
        .gmii_col(1'b0), .gmii_crs(1'b0),
        .mdc(), .mdio_i(1'b1), .mdio_o(), .mdio_oe(),
        .scan_en(scan_en), .test_mode(test_mode)
    );

    reg [15:0] len [0:2];
    reg        rst0 [0:8191];
    reg        rst1 [0:8191];
    reg        rst2 [0:8191];
    integer errors = 0, checked = 0;
    reg [2:0] done = 0;

    function automatic pat(input integer chain, input integer i);
        // a fixed pseudo-random bit per position
        reg [31:0] h;
        begin
            h = (i + 1) * 32'h9E3779B1 + chain * 32'h85EBCA6B;
            h = h ^ (h >> 15);
            pat = h[3] ^ h[11] ^ h[20];
        end
    endfunction

    // automatic: the three chains run in parallel, each needs its own variables
    task automatic run_chain(input integer c);
        integer i, n; reg exp, got;
        begin
            n = len[c];
            for (i = 0; i < 2 * n; i = i + 1) begin
                // sample the scan output and drive the scan input in the low phase of the clock;
                // the first sample is taken before the first shift edge
                if (i > 0) begin
                    case (c) 0: @(negedge clk); 1: @(negedge tx_clk); default: @(negedge rx_clk); endcase
                    #1;
                end
                got = rx_data[c];
                if (i < n) begin
                    exp = (c == 0) ? rst0[i] : (c == 1) ? rst1[i] : rst2[i];
                    if (exp !== 1'bx) begin
                        checked = checked + 1;
                        if (got !== exp) begin
                            errors = errors + 1;
                            if (errors <= 10) $display("ERROR chain %0d bit %0d: reset value %b, expected %b", c, i, got, exp);
                        end
                    end
                    cfg_wdata[c] = pat(c, i);
                end else begin
                    checked = checked + 1;
                    if (got !== pat(c, i - n)) begin
                        errors = errors + 1;
                        if (errors <= 10) $display("ERROR chain %0d flush bit %0d: %b, expected %b", c, i - n, got, pat(c, i - n));
                    end
                    cfg_wdata[c] = 1'b0;
                end
            end
            done[c] = 1'b1;
        end
    endtask

    initial begin
        $readmemh("tb/vec/scan3_len.hex", len);
        $readmemb("tb/vec/scan3_rst_0.bin", rst0);
        $readmemb("tb/vec/scan3_rst_1.bin", rst1);
        $readmemb("tb/vec/scan3_rst_2.bin", rst2);
        // reset is held until shifting starts, so that no functional clock edge disturbs
        // the reset state; at 321 ns all three clocks are in their low phase
        #321 scan_en = 1; rst_n = 1;
        #1;
        fork run_chain(0); run_chain(1); run_chain(2); join
        $display("scan chains: %0d + %0d + %0d flip-flops, %0d bits checked", len[0], len[1], len[2], checked);
        if (errors == 0) $display("RESULT: PASS (scan)");
        else             $display("RESULT: FAIL (scan), %0d errors", errors);
        $finish;
    end
endmodule
