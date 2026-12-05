// Small shared blocks: CRC-32 nibble step, reset synchronizer, bit synchronizer.
`default_nettype none

// One MII nibble (LSB first on the wire) through the IEEE 802.3 CRC-32,
// reflected form, polynomial 0x04C11DB7 (0xEDB88320 reflected).
module crc32_nibble (
    input  wire [31:0] crc_in,
    input  wire [3:0]  d,
    output reg  [31:0] crc_out
);
    integer i;
    always @* begin
        crc_out = crc_in;
        for (i = 0; i < 4; i = i + 1)
            crc_out = (crc_out >> 1) ^ ((crc_out[0] ^ d[i]) ? 32'hEDB88320 : 32'h0);
    end
endmodule

// Asynchronous assert, synchronous release.
module reset_sync (
    input  wire clk,
    input  wire arst_n,
    output wire rst_n
);
    reg [1:0] ff;
    always @(posedge clk or negedge arst_n)
        if (!arst_n) ff <= 2'b00;
        else         ff <= {ff[0], 1'b1};
    assign rst_n = ff[1];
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
`default_nettype wire
