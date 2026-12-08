// Scan test patterns on the gate-level netlist (run after the flow, see scripts/gl_sim.sh).
// The patterns and the values expected from the circuit come from scripts/fault_sim.py; this
// test bench applies a sample of them to the placed-and-routed netlist the way a tester would,
// and so checks the simulator that produced them against the event-driven simulation:
//
//   1. good circuit: for each pattern, load the three chains (scan_en high, all clocks),
//      apply the data inputs, compare the outputs, pulse the clock of one domain (or pulse
//      rst_n for a reset pattern), and compare what the chains shift out;
//   2. fault checks: a net is forced to its stuck value, the pattern that the fault simulator
//      says detects it is applied, and the test must see a mismatch.
//
// tb/vec/scan3_pat_chk.txt: first line <patterns> <fault checks>, then one pattern per line
// (format in scripts/fault_sim.py). tb/vec/scan3_pat_faults.v holds the force statements.
`timescale 1ns/1ps
module tb_scan_pat3;
    localparam NI = 74, NO = 72, LM = 4096;

    reg clk = 0, tx_clk = 0, rx_clk = 0, rst_n = 0;
    reg scan_en = 1, test_mode = 1;
    reg  [NI-1:0] din = 0;
    reg  [2:0]    si = 0;

    wire        gmii_col, gmii_crs, gmii_rx_dv, gmii_rx_er, m_axis_tready, mdio_i;
    wire        penable, psel, pwrite, s_axis_tlast, s_axis_tvalid;
    wire [7:0]  gmii_rxd, paddr, pwdata_t;
    wire [31:0] s_axis_tdata;
    wire [3:0]  s_axis_tkeep;
    wire [2:0]  s_axis_tuser;
    assign {gmii_col, gmii_crs, gmii_rx_dv, gmii_rx_er, m_axis_tready, mdio_i, penable, psel, pwrite,
            s_axis_tlast, s_axis_tvalid, gmii_rxd, paddr, pwdata_t, s_axis_tdata, s_axis_tkeep,
            s_axis_tuser} = din;
    // pwdata[2:0] are the scan inputs while the chains shift
    wire [7:0]  pwdata = scan_en ? {pwdata_t[7:3], si} : pwdata_t;

    wire        gmii_gtx_clk, gmii_tx_en, gmii_tx_er, irq, m_axis_tlast, m_axis_tvalid;
    wire        mdc, mdio_o, mdio_oe, pps, pready, s_axis_tready;
    wire [7:0]  gmii_txd, m_axis_tuser, prdata;
    wire [31:0] m_axis_tdata;
    wire [3:0]  m_axis_tkeep;
    wire [NO-1:0] dout = {gmii_gtx_clk, gmii_tx_en, gmii_tx_er, irq, m_axis_tlast, m_axis_tvalid, mdc,
                          mdio_o, mdio_oe, pps, pready, s_axis_tready, gmii_txd, m_axis_tdata,
                          m_axis_tkeep, m_axis_tuser, prdata};
    wire [2:0]  so = m_axis_tdata[2:0];

    eth_mac_top dut (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep), .s_axis_tlast(s_axis_tlast),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready), .s_axis_tuser(s_axis_tuser),
        .m_axis_tdata(m_axis_tdata), .m_axis_tkeep(m_axis_tkeep), .m_axis_tlast(m_axis_tlast),
        .m_axis_tvalid(m_axis_tvalid), .m_axis_tready(m_axis_tready), .m_axis_tuser(m_axis_tuser),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .irq(irq), .pps(pps),
        .gmii_tx_clk(tx_clk), .clk125(1'b0), .gmii_gtx_clk(gmii_gtx_clk),
        .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er),
        .gmii_rx_clk(rx_clk), .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .gmii_col(gmii_col), .gmii_crs(gmii_crs),
        .mdc(mdc), .mdio_i(mdio_i), .mdio_o(mdio_o), .mdio_oe(mdio_oe),
        .scan_en(scan_en), .test_mode(test_mode)
    );

    `include "tb/vec/scan3_pat_faults.v"

    reg [15:0]   len [0:2];
    integer      n0, n1, n2, lmax;
    integer      fd, r, np, nf, p, k;
    reg [7:0]    kind;
    integer      dom;
    reg [NI-1:0] pin;
    reg [NO-1:0] pout;
    reg [LM-1:0] ld0, ld1, ld2;         // bit i: the i-th bit shifted in
    reg [LM-1:0] nx0, nx1, nx2;         // what this pattern leaves in the chains
    reg [LM-1:0] ex0, ex1, ex2;         // what the chains hold now; bit i: the i-th bit shifted out
    integer      bits = 0, miss = 0, errors = 0, seen = 0;

    // shifts the chains by the length of the longest one: unloads what they hold (compared
    // with ex0..2 if cmp) while ld0..2 are loaded. A shorter chain gets its bits last.
    task shift(input cmp);
        integer i;
        begin
            for (i = 0; i < lmax; i = i + 1) begin
                #5;
                if (cmp) begin
                    if (i < n0 && ex0[i] !== 1'bx) begin bits = bits + 1; if (so[0] !== ex0[i]) miss = miss + 1; end
                    if (i < n1 && ex1[i] !== 1'bx) begin bits = bits + 1; if (so[1] !== ex1[i]) miss = miss + 1; end
                    if (i < n2 && ex2[i] !== 1'bx) begin bits = bits + 1; if (so[2] !== ex2[i]) miss = miss + 1; end
                end
                si[0] = (i >= lmax - n0) ? ld0[i - (lmax - n0)] : 1'b0;
                si[1] = (i >= lmax - n1) ? ld1[i - (lmax - n1)] : 1'b0;
                si[2] = (i >= lmax - n2) ? ld2[i - (lmax - n2)] : 1'b0;
                #5  clk = 1; tx_clk = 1; rx_clk = 1;
                #10 clk = 0; tx_clk = 0; rx_clk = 0;
            end
        end
    endtask

    task capture;
        integer i;
        begin
            #5 din = pin;
            if (kind == "C") begin
                scan_en = 0;
                #15;
                for (i = 0; i < NO; i = i + 1)
                    if (pout[i] !== 1'bx) begin bits = bits + 1; if (dout[i] !== pout[i]) miss = miss + 1; end
                case (dom)
                    0:       begin clk    = 1; #10 clk    = 0; end
                    1:       begin tx_clk = 1; #10 tx_clk = 0; end
                    default: begin rx_clk = 1; #10 rx_clk = 0; end
                endcase
            end else begin
                #5 rst_n = 0;
                #20 rst_n = 1;
            end
            #5 scan_en = 1;
        end
    endtask

    task read_pattern;
        begin
            r = $fscanf(fd, "%s %d %b %b %b %b %b %b %b %b\n", kind, dom, pin, pout, ld0, ld1, ld2, nx0, nx1, nx2);
            if (r != 10) begin $display("ERROR: pattern file, %0d fields read", r); $finish; end
        end
    endtask

    initial begin
        $readmemh("tb/vec/scan3_len.hex", len);
        n0 = len[0]; n1 = len[1]; n2 = len[2];
        lmax = (n0 > n1) ? ((n0 > n2) ? n0 : n2) : ((n1 > n2) ? n1 : n2);
        fd = $fopen("tb/vec/scan3_pat_chk.txt", "r");
        r = $fscanf(fd, "%d %d\n", np, nf);
        #100 rst_n = 1;

        // 1. the good circuit must answer every pattern as predicted
        for (p = 0; p < np; p = p + 1) begin
            read_pattern;
            shift(p > 0);
            capture;
            ex0 = nx0; ex1 = nx1; ex2 = nx2;
        end
        ld0 = 0; ld1 = 0; ld2 = 0;
        shift(1'b1);
        $display("scan patterns: %0d applied, %0d bits compared, %0d mismatches", np, bits, miss);
        if (miss != 0) errors = errors + 1;

        // 2. with a fault forced, the pattern that should detect it must fail
        for (k = 0; k < nf; k = k + 1) begin
            read_pattern;
            miss = 0;
            fault_on(k);
            shift(1'b0);
            capture;
            ex0 = nx0; ex1 = nx1; ex2 = nx2;
            ld0 = 0; ld1 = 0; ld2 = 0;
            shift(1'b1);
            fault_off(k);
            if (miss != 0) seen = seen + 1;
            else begin errors = errors + 1; $display("ERROR: fault check %0d not detected", k); end
        end
        $display("fault checks: %0d of %0d forced faults detected by their pattern", seen, nf);
        if (errors == 0) $display("RESULT: PASS (scan patterns)");
        else             $display("RESULT: FAIL (scan patterns)");
        $finish;
    end
endmodule
