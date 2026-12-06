// Self-checking testbench for eth_mac_top. Stimulus and expected responses come
// from tb/gen_vectors.py (FCS computed with zlib). Works on RTL and on the
// gate-level netlist (add the cell models, see scripts/gl_sim.sh).
`timescale 1ns/1ps
module tb_eth_mac;
    reg clk = 0, tx_clk = 0, rx_clk = 0, rst_n = 0;
    always #10     clk    = ~clk;      // 50 MHz host clock
    always #19.998 tx_clk = ~tx_clk;   // 25 MHz MII clocks, unrelated phases
    always #20.003 rx_clk = ~rx_clk;

    reg  [7:0] tx_data = 0;  reg tx_valid = 0, tx_last = 0;  wire tx_ready;
    wire [7:0] rx_data;      wire rx_valid, rx_last, rx_err;  reg rx_ready = 0;
    reg  [3:0] cfg_addr = 0; reg [7:0] cfg_wdata = 0; reg cfg_we = 0; wire [7:0] cfg_rdata;
    wire [3:0] mii_txd; wire mii_tx_en, mii_tx_er;
    reg  [3:0] mii_rxd = 0; reg mii_rx_dv = 0, mii_rx_er = 0;
    wire mdc, mdio_o, mdio_oe; reg phy_drive = 0, phy_bit = 1;
    wire mdio_line = mdio_oe ? mdio_o : (phy_drive ? phy_bit : 1'b1);   // pulled up

    eth_mac_top dut (
        .clk(clk), .rst_n(rst_n),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_last(tx_last), .tx_ready(tx_ready),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_last(rx_last), .rx_err(rx_err), .rx_ready(rx_ready),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata), .cfg_we(cfg_we), .cfg_rdata(cfg_rdata),
        .mii_tx_clk(tx_clk), .mii_txd(mii_txd), .mii_tx_en(mii_tx_en), .mii_tx_er(mii_tx_er),
        .mii_rx_clk(rx_clk), .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv), .mii_rx_er(mii_rx_er),
        .mdc(mdc), .mdio_i(mdio_line), .mdio_o(mdio_o), .mdio_oe(mdio_oe),
        .scan_en(1'b0), .test_mode(1'b0)
    );

    reg [15:0] tx_in  [0:65535];
    reg [15:0] tx_exp [0:65535];
    reg [15:0] rx_in  [0:65535];
    reg [15:0] rx_exp [0:65535];
    reg [15:0] counts [0:1];
    integer errors = 0;
    integer tx_frames = 0, rx_frames = 0;
    reg tx_drv_done = 0, rx_drv_done = 0, tx_mon_done = 0, rx_mon_done = 0;
    reg rx_stall = 0;

    task fail(input [8*60-1:0] msg);
        begin
            errors = errors + 1;
            if (errors <= 20) $display("ERROR @%0t: %0s", $time, msg);
        end
    endtask

    // ---------------- register access ----------------
    task cfg_write(input [3:0] a, input [7:0] d);
        begin
            @(negedge clk); cfg_addr = a; cfg_wdata = d; cfg_we = 1;
            @(negedge clk); cfg_we = 0;
        end
    endtask
    task cfg_read(input [3:0] a, output [7:0] d);
        begin
            @(negedge clk); cfg_addr = a;
            @(negedge clk); d = cfg_rdata;
        end
    endtask

    // ---------------- PHY management model ----------------
    // Register 2 of PHY 5 reads 0xC0DE; writes are captured.
    reg [63:0] md_sh = 0; integer md_cnt = -1; reg [15:0] phy_wr_data = 0; reg [9:0] phy_wr_addr = 0;
    reg [15:0] phy_rd_val = 16'hC0DE; reg md_read = 0;
    integer md_ones = 0;
    always @(posedge mdc) begin
        if (md_cnt < 0) begin                 // hunting for preamble + start
            if (mdio_line) md_ones = md_ones + 1;
            else begin
                if (md_ones >= 32) md_cnt = 33;   // this was the first start bit (index 32)
                md_ones = 0;
            end
        end else begin
            md_sh = {md_sh[62:0], mdio_line};
            // md_cnt = index of the bit just sampled
            if (md_cnt == 45) md_read = (md_sh[11:10] == 2'b10) && (md_sh[9:5] == 5'd5) && (md_sh[4:0] == 5'd2);
            if (md_read && md_cnt >= 46 && md_cnt <= 62) begin
                #10 phy_drive = 1; phy_bit = (md_cnt == 46) ? 1'b0 : phy_rd_val[62 - md_cnt];
            end
            if (md_cnt == 63) begin
                if (!md_read && md_sh[29:28] == 2'b01) begin
                    phy_wr_addr = md_sh[27:18]; phy_wr_data = md_sh[15:0];
                end
                #10 phy_drive = 0; md_read = 0; md_cnt = -1; md_ones = 0;
            end else md_cnt = md_cnt + 1;
        end
    end

    // ---------------- host transmit driver ----------------
    integer ti = 0, k;
    task tx_driver;
        begin
            while (tx_in[ti][15:12] != 4'hF) begin
                if (tx_in[ti][11:8] == 4'h5) begin
                    for (k = 0; k < tx_in[ti][7:0] * 16; k = k + 1) @(negedge clk);
                end else begin
                    @(negedge clk);
                    while ($random % 4 == 0) @(negedge clk);      // idle gaps from the host
                    tx_data = tx_in[ti][7:0]; tx_last = (tx_in[ti][11:8] == 4'h2); tx_valid = 1;
                    @(posedge clk);
                    while (!tx_ready) @(posedge clk);
                    #1 tx_valid = 0; tx_last = 0;
                end
                ti = ti + 1;
            end
            tx_drv_done = 1;
        end
    endtask

    // ---------------- MII transmit monitor ----------------
    integer te = 0, gap = 1000; reg in_frame = 0, saw_er = 0;
    always @(posedge tx_clk) begin
        if (mii_tx_en) begin
            if (!in_frame) begin
                if (gap < 24) fail("inter-frame gap shorter than 96 bit times");
                in_frame = 1; saw_er = 0;
            end
            if (tx_exp[te][15:12] == 4'h4) saw_er = saw_er | mii_tx_er;
            else begin
                if (tx_exp[te][15:12] != 4'h1 || tx_exp[te][3:0] !== mii_txd) fail("TX nibble mismatch");
                if (mii_tx_er !== 1'b0) fail("unexpected TX_ER");
                te = te + 1;
            end
        end else begin
            if (in_frame) begin
                in_frame = 0; gap = 0; tx_frames = tx_frames + 1;
                if (tx_exp[te][15:12] == 4'h4) begin
                    if (!saw_er) fail("aborted frame without TX_ER");
                end else if (tx_exp[te][15:12] != 4'h2) fail("TX frame ended early");
                te = te + 1;
                if (tx_exp[te][15:12] == 4'hF) tx_mon_done = 1;
            end
            gap = gap + 1;
        end
    end

    // ---------------- MII receive driver ----------------
    integer ri = 0, j;
    task rx_driver;
        begin
            while (rx_in[ri][15:12] != 4'hF) begin
                case (rx_in[ri][15:12])
                4'h1, 4'h3: begin
                    @(negedge rx_clk); mii_rx_dv = 1; mii_rxd = rx_in[ri][3:0]; mii_rx_er = (rx_in[ri][15:12] == 4'h3);
                end
                4'h2: for (j = 0; j < rx_in[ri][7:0]; j = j + 1) begin
                    @(negedge rx_clk); mii_rx_dv = 0; mii_rxd = 0; mii_rx_er = 0;
                end
                4'h4: begin @(negedge rx_clk); mii_rx_dv = 0; rx_stall = rx_in[ri][0]; end
                4'h5: begin @(negedge rx_clk); mii_rx_dv = 0; cfg_write(4'd6, rx_in[ri][7:0]); end
                default: ;
                endcase
                ri = ri + 1;
            end
            rx_drv_done = 1;
        end
    endtask

    // ---------------- host receive monitor ----------------
    integer re = 0;
    always @(negedge clk) rx_ready = !rx_stall && ($random % 4 != 0);
    always @(posedge clk) if (rx_valid && rx_ready) begin
        if (rx_exp[re][15:12] == 4'h4) begin
            if (rx_last) begin
                if (!rx_err) fail("errored frame delivered without rx_err");
                re = re + 1; rx_frames = rx_frames + 1;
            end
        end else begin
            if (rx_exp[re][7:0] !== rx_data) fail("RX byte mismatch");
            case (rx_exp[re][15:12])
            4'h1: if (rx_last !== 1'b0) fail("unexpected rx_last");
            4'h2: begin if (rx_last !== 1'b1 || rx_err !== 1'b0) fail("good frame end expected"); rx_frames = rx_frames + 1; end
            4'h3: begin if (rx_last !== 1'b1 || rx_err !== 1'b1) fail("bad frame end expected");  rx_frames = rx_frames + 1; end
            default: fail("data after the end of the expected list");
            endcase
            re = re + 1;
        end
        if (rx_exp[re][15:12] == 4'hF) rx_mon_done = 1;
    end

    // ---------------- sequence ----------------
    initial begin #4_000_000; $display("RESULT: FAIL (watchdog, simulation hung)"); $finish; end
    reg [7:0] d, d2;
    initial begin
        $readmemh("tb/vec/tx_in.hex",  tx_in);
        $readmemh("tb/vec/tx_exp.hex", tx_exp);
        $readmemh("tb/vec/rx_in.hex",  rx_in);
        $readmemh("tb/vec/rx_exp.hex", rx_exp);
        $readmemh("tb/vec/counts.hex", counts);
`ifdef VCD
        $dumpfile("tb/out/eth.vcd");
        $dumpvars(0, clk, tx_clk, rx_clk, rst_n, tx_data, tx_valid, tx_last, tx_ready,
                  rx_data, rx_valid, rx_last, rx_err, rx_ready, mii_txd, mii_tx_en, mii_tx_er,
                  mii_rxd, mii_rx_dv, mii_rx_er, mdc, mdio_line, mdio_oe);
`endif
        repeat (10) @(negedge clk);
        rst_n = 1;
        repeat (10) @(negedge clk);

        // registers
        cfg_write(0, 8'h02); cfg_write(1, 8'h12); cfg_write(2, 8'h34);
        cfg_write(3, 8'h56); cfg_write(4, 8'h78); cfg_write(5, 8'h9A);
        cfg_read(3, d); if (d !== 8'h56) fail("register read back");

        // MDIO read of PHY 5 register 2, then a write
        cfg_write(7, 8'd5); cfg_write(8, 8'd2); cfg_write(11, 8'h01);
        cfg_read(11, d); if (d[0] !== 1'b1) fail("MDIO busy not set");
        while (d[0]) cfg_read(11, d);
        cfg_read(12, d); cfg_read(13, d2);
        if ({d2, d} !== 16'hC0DE) begin fail("MDIO read data"); $display("  got %h", {d2, d}); end
        cfg_write(8, 8'd17); cfg_write(9, 8'h5A); cfg_write(10, 8'hA5); cfg_write(11, 8'h02);
        cfg_read(11, d); while (d[0]) cfg_read(11, d);
        if (phy_wr_addr !== {5'd5, 5'd17} || phy_wr_data !== 16'hA55A) fail("MDIO write");
        $display("MDIO read and write checked");

        cfg_write(6, 8'b1100);                 // TX and RX on
        repeat (20) @(negedge clk);
        fork
            tx_driver;
            rx_driver;
        join
        fork : wait_done
            begin wait (tx_mon_done && rx_mon_done); disable wait_done; end
            begin #5_000_000; fail("timeout waiting for the monitors"); disable wait_done; end
        join
        repeat (200) @(negedge clk);
        cfg_read(14, d); if (d !== counts[0][7:0]) begin fail("good frame counter"); $display("  got %0d", d); end
        cfg_read(15, d); if (d !== counts[1][7:0]) begin fail("bad frame counter");  $display("  got %0d", d); end

        $display("TX frames seen on MII: %0d, RX frames delivered to host: %0d", tx_frames, rx_frames);
        if (errors == 0) $display("RESULT: PASS");
        else             $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end
endmodule
