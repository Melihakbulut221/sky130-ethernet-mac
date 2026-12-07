// Frame buffer in one clock domain on top of a 32-bit two-port SRAM (one write port, one
// read port). Frames are stored as:  header word, then the data bytes packed four per word,
// first byte in bits [7:0].
//
// Write side: data words go in while a frame arrives; w_commit writes the header and makes
// the frame visible to the reader, w_abort throws the partial frame away. That is what
// lets the MAC drop a bad received frame, or start transmitting only once a frame is complete.
//
// Read side: when a frame is committed the reader fetches its header (r_hdr_valid, r_hdr),
// then streams the data words. After the last word it waits for r_release (free the space)
// or r_rewind (stream the same frame again, used for retransmission after a collision).
//
// The buffer occupies WORDS words of the SRAM starting at BASE, so two buffers can share
// one memory as long as only one of them writes and one of them reads at a time: a reader
// only starts on a frame while r_enable is high, and r_parked tells that it will not touch
// the memory as long as r_ready stays low.
//
// w_patch overwrites selected bytes of a data word of the frame being written (word index
// w_patch_idx, byte enables w_patch_mask); used to put checksums into a frame before commit.
`default_nettype none
module frame_buf #(
    parameter [8:0] BASE  = 9'd0,
    parameter [9:0] WORDS = 10'd512
) (
    input  wire        clk,
    input  wire        rst_n,

    // write side
    input  wire        w_valid,
    input  wire [31:0] w_data,
    output wire        w_ready,      // room for one more data word
    input  wire        w_commit,     // not together with w_valid
    input  wire [31:0] w_hdr,        // [10:0] length in bytes, [31:11] free for flags
    input  wire        w_abort,
    input  wire        w_patch,      // not together with w_valid or w_commit
    input  wire [8:0]  w_patch_idx,
    input  wire [31:0] w_patch_data,
    input  wire [3:0]  w_patch_mask,
    output wire [9:0]  level,        // words in use, including the frame being written

    // read side
    input  wire        r_enable,     // allow the reader to start on the next frame
    output wire        r_avail,      // a committed frame is waiting and the reader is idle
    output wire        r_idle,
    output wire        r_parked,     // header and first words loaded, waiting for r_ready
    output reg         r_hdr_valid,
    output reg  [31:0] r_hdr,
    output wire        r_valid,
    output wire [31:0] r_data,
    output wire [1:0]  r_nb,         // valid bytes in this word, minus one
    output wire        r_last,
    input  wire        r_ready,
    output wire        r_done,       // every word of the frame has been handed over
    input  wire        r_release,
    input  wire        r_rewind,
    input  wire        r_incr,       // static: free the space word by word as it is read
                                     // (frames can follow each other more closely; no rewind)

    // SRAM write port
    output wire        s0_en,
    output wire [8:0]  s0_addr,
    output wire [31:0] s0_din,
    output wire [3:0]  s0_wmask,
    // SRAM read port: data valid in the cycle after s1_en
    output wire        s1_en,
    output wire [8:0]  s1_addr,
    input  wire [31:0] s1_dout
);
    localparam [8:0] LAST = BASE + WORDS[8:0] - 9'd1;

    function [8:0] nxt(input [8:0] a);
        nxt = (a == LAST) ? BASE : a + 9'd1;
    endfunction

    // ---------------- write side ----------------
    reg [8:0] head;        // header address of the frame being written
    reg [8:0] wp;          // next data word
    reg [9:0] cur;         // words of the frame being written, header included
    reg [9:0] used;        // words of committed frames
    reg [8:0] frames;      // committed frames not yet released (at most WORDS / 2)

    wire [9:0] total = used + cur;
    assign level   = total;
    // after the commit of a frame that fills the buffer exactly, total is WORDS + 1 (the
    // header slot of the next frame is counted before there is room for it)
    assign w_ready = (total < WORDS);
    wire   wr      = w_valid & w_ready;

    wire [9:0] pa  = {1'b0, head} + 10'd1 + {1'b0, w_patch_idx};
    wire [9:0] paw = (pa > {1'b0, LAST}) ? pa - WORDS : pa;

    assign s0_en    = wr | w_commit | w_patch;
    assign s0_addr  = w_patch ? paw[8:0] : w_commit ? head : wp;
    assign s0_din   = w_patch ? w_patch_data : w_commit ? w_hdr : w_data;
    assign s0_wmask = w_patch ? w_patch_mask : 4'hF;

    // ---------------- read side ----------------
    localparam R_IDLE = 2'd0, R_HDR = 2'd1, R_DATA = 2'd2;
    reg [1:0] rs;
    reg [8:0] fp;          // header address of the frame being read
    reg [8:0] ra;          // next address to fetch
    reg [8:0] wl;          // words still to fetch
    reg [8:0] wd;          // words still to hand over
    reg       infl;        // a fetch was issued in the previous cycle
    reg [31:0] q0, q1;     // two-word skid buffer behind the SRAM
    reg       v0, v1;

    wire [8:0] nwords = (r_hdr[10:0] + 11'd3) >> 2;
    wire [9:0] fwords = {1'b0, nwords} + 10'd1;

    wire start = (rs == R_IDLE) & r_enable & (frames != 9'd0);
    wire pop   = v0 & r_ready;
    // keep at most two words between the SRAM and the consumer
    wire [1:0] held = {1'b0, v0} + {1'b0, v1} + {1'b0, infl};
    wire fetch = (rs == R_DATA) & (wl != 9'd0) & ((held < 2'd2) | (pop & (held == 2'd2)));

    assign s1_en   = start | fetch;
    assign s1_addr = start ? fp : ra;

    assign r_valid = v0;
    assign r_data  = q0;
    assign r_last  = (wd == 9'd1);
    assign r_nb    = r_last ? (r_hdr[1:0] - 2'd1) : 2'd3;
    assign r_done  = (rs == R_DATA) & (wd == 9'd0);
    assign r_idle   = (rs == R_IDLE);
    assign r_avail  = (rs == R_IDLE) & (frames != 9'd0);
    assign r_parked = (rs == R_DATA) & ~infl & ((wl == 9'd0) | (held == 2'd2));

    wire release_ok = r_release & r_done;
    // a word is free once it has been read from the memory (header: start, data: fetch)
    wire [9:0] freed = r_incr ? ({9'd0, start} + {9'd0, fetch}) : (release_ok ? fwords : 10'd0);
    wire rewind_ok  = r_rewind & r_done & ~r_release;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            head <= BASE; wp <= nxt(BASE); cur <= 10'd1; used <= 10'd0; frames <= 9'd0;
            rs <= R_IDLE; fp <= BASE; ra <= BASE; wl <= 9'd0; wd <= 9'd0; infl <= 1'b0;
            q0 <= 32'd0; q1 <= 32'd0; v0 <= 1'b0; v1 <= 1'b0;
            r_hdr_valid <= 1'b0; r_hdr <= 32'd0;
        end else begin
            // write pointers
            if (w_abort) begin
                wp <= nxt(head); cur <= 10'd1;
            end else if (w_commit) begin
                head <= wp; wp <= nxt(wp); cur <= 10'd1;
            end else if (wr) begin
                wp <= nxt(wp); cur <= cur + 10'd1;
            end
            used   <= used + ((w_commit & ~w_abort) ? cur : 10'd0) - freed;
            frames <= frames + {8'd0, w_commit & ~w_abort} - {8'd0, release_ok};

            // reader
            infl <= fetch;
            if (fetch) begin ra <= nxt(ra); wl <= wl - 9'd1; end
            if (pop)   wd <= wd - 9'd1;
            // skid buffer: q0 is the head
            case ({infl, pop})
                2'b10: if (!v0) begin q0 <= s1_dout; v0 <= 1'b1; end
                       else     begin q1 <= s1_dout; v1 <= 1'b1; end
                2'b01: begin q0 <= q1; v0 <= v1; v1 <= 1'b0; end
                2'b11: if (v1)  begin q0 <= q1; q1 <= s1_dout; end
                       else     begin q0 <= s1_dout; end
                default: ;
            endcase

            case (rs)
            R_IDLE: if (start) rs <= R_HDR;
            R_HDR: begin
                r_hdr <= s1_dout; r_hdr_valid <= 1'b1;
                ra <= nxt(fp);
                wl <= (s1_dout[10:0] + 11'd3) >> 2;
                wd <= (s1_dout[10:0] + 11'd3) >> 2;
                rs <= R_DATA;
            end
            R_DATA: begin
                if (release_ok) begin
                    fp <= ra; r_hdr_valid <= 1'b0; rs <= R_IDLE;
                end else if (rewind_ok) begin
                    ra <= nxt(fp); wl <= nwords; wd <= nwords;
                end
            end
            default: rs <= R_IDLE;
            endcase
        end
endmodule
`default_nettype wire
