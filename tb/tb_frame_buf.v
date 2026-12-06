// Unit test of frame_buf.v (version 2): fill the buffer exactly with frames of 16 words
// (header + 15 data words, the size of a 60-byte frame), try to write one frame more while
// nothing is read, then read everything back and compare.
//   iverilog -g2005 -o tb/out/fb tb/tb_frame_buf.v rtl/frame_buf.v && vvp -n tb/out/fb
`timescale 1ns/1ps
module tb_frame_buf;
    reg clk = 0, rst_n = 0;
    always #10 clk = ~clk;

    reg         w_valid = 0, w_commit = 0, w_abort = 0;
    reg  [31:0] w_data = 0, w_hdr = 0;
    wire        w_ready;
    wire [9:0]  level;
    reg         r_enable = 0, r_ready = 0, r_release = 0, r_rewind = 0;
    wire        r_hdr_valid, r_valid, r_last, r_done;
    wire [31:0] r_hdr, r_data;
    wire [1:0]  r_nb;
    wire        s0_en, s1_en;
    wire [8:0]  s0_addr, s1_addr;
    wire [31:0] s0_din;
    reg  [31:0] s1_dout;
    reg  [31:0] mem [0:511];

    frame_buf dut (
        .clk(clk), .rst_n(rst_n),
        .w_valid(w_valid), .w_data(w_data), .w_ready(w_ready), .w_commit(w_commit), .w_hdr(w_hdr),
        .w_abort(w_abort), .level(level),
        .r_enable(r_enable), .r_hdr_valid(r_hdr_valid), .r_hdr(r_hdr), .r_valid(r_valid),
        .r_data(r_data), .r_nb(r_nb), .r_last(r_last), .r_ready(r_ready), .r_done(r_done),
        .r_release(r_release), .r_rewind(r_rewind),
        .s0_en(s0_en), .s0_addr(s0_addr), .s0_din(s0_din),
        .s1_en(s1_en), .s1_addr(s1_addr), .s1_dout(s1_dout));

    always @(posedge clk) begin
        if (s0_en) mem[s0_addr] <= s0_din;
        if (s1_en) s1_dout <= mem[s1_addr];
    end

    integer errors = 0, f, i, accepted, got;

    // one frame of 15 words; returns in `accepted` how many words the buffer took
    task write_frame(input integer id);
        begin
            accepted = 0;
            for (i = 0; i < 15; i = i + 1) begin
                @(negedge clk);
                if (w_ready) begin
                    w_valid = 1; w_data = {16'hF000 | id[15:0], i[15:0]};
                    accepted = accepted + 1;
                    @(negedge clk); w_valid = 0;
                end
            end
            @(negedge clk);
            if (accepted == 15) begin w_commit = 1; w_hdr = 32'd60; end
            else                      w_abort = 1;
            @(negedge clk); w_commit = 0; w_abort = 0;
        end
    endtask

    task read_frame(input integer id);
        begin
            r_enable = 1;
            @(negedge clk);
            while (!r_hdr_valid) @(negedge clk);
            if (r_hdr[10:0] != 11'd60) begin
                errors = errors + 1;
                $display("ERROR frame %0d: header %h", id, r_hdr);
            end
            got = 0; r_ready = 1;
            while (!r_done) begin
                if (r_valid) begin
                    if (r_data !== {16'hF000 | id[15:0], got[15:0]}) begin
                        errors = errors + 1;
                        if (errors < 10) $display("ERROR frame %0d word %0d: %h", id, got, r_data);
                    end
                    got = got + 1;
                end
                @(negedge clk);
            end
            r_ready = 0;
            if (got != 15) begin errors = errors + 1; $display("ERROR frame %0d: %0d words", id, got); end
            r_release = 1; @(negedge clk); r_release = 0; @(negedge clk);
        end
    endtask

    initial begin
        repeat (4) @(negedge clk); rst_n = 1; repeat (2) @(negedge clk);
        for (f = 0; f < 32; f = f + 1) begin
            write_frame(f);
            if (accepted != 15) begin errors = errors + 1; $display("ERROR: frame %0d did not fit", f); end
        end
        $display("after 32 frames of 16 words: level %0d, w_ready %b", level, w_ready);
        if (w_ready) begin errors = errors + 1; $display("ERROR: the full buffer still takes data"); end
        write_frame(99);                                   // must find no room
        if (accepted != 0) begin errors = errors + 1; $display("ERROR: %0d words written into a full buffer", accepted); end
        for (f = 0; f < 32; f = f + 1) read_frame(f);
        // the freed space must be usable again
        write_frame(33); if (accepted != 15) begin errors = errors + 1; $display("ERROR: no room after release"); end
        read_frame(33);
        if (errors == 0) $display("RESULT: PASS (frame_buf)");
        else             $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end
    initial begin #20000000; $display("RESULT: FAIL (watchdog)"); $finish; end
endmodule
