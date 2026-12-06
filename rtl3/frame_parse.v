// Looks at a frame as it passes by in 32-bit words (first byte in bits [7:0]) and works out
// what the checksum offload and the timestamping need:
//   - VLAN tag (0x8100) present: everything behind it moves by four bytes, that is one word
//   - IPv4 with a 20-byte header: ones'-complement sum of the header
//   - TCP or UDP in an unfragmented IPv4 packet: sum of the pseudo header and the segment
//   - PTP over Ethernet (0x88F7): message type and sequence number
// The sums follow RFC 1071. On receive both must come out as 0xFFFF. On transmit the host
// leaves the checksum fields zero and the complement of the sum is written into the frame.
// Bytes behind the end of the IP packet (padding, FCS) are left out by counting down the
// packet length; the caller checks that the frame is at least need_len bytes long.
// Results are valid in the cycle after the last word.
`default_nettype none
module frame_parse (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clr,          // before the first word of a frame
    input  wire        v,
    input  wire [31:0] d,

    output reg         vlan,
    output reg         is_ip4,
    output wire [15:0] ip_sum,
    output reg         l4_tcp,
    output reg         l4_udp,
    output reg         frag,
    output wire        l4_done,      // every byte of the segment has been seen
    output wire [15:0] l4_sum,
    output reg         udp_zero,     // UDP checksum field is zero: sender did not compute one
    output wire [10:0] need_len,     // frame length that holds the whole IP packet
    output reg         ptp,
    output reg  [3:0]  ptp_msg,
    output reg  [15:0] ptp_seq
);
    reg [3:0]  e;                    // word index, not counting a VLAN tag; saturates at 15
    reg [19:0] ipacc;
    reg [26:0] l4acc;
    reg [15:0] totlen;
    reg [15:0] l4rem;                // bytes of the segment still to come

    wire [7:0] b0 = d[7:0], b1 = d[15:8], b2 = d[23:16], b3 = d[31:24];
    wire [15:0] lo = {b0, b1};       // network byte order
    wire [15:0] hi = {b2, b3};

    // segment bytes in this word, cut off at the end of the packet
    wire [2:0]  room  = (e == 4'd8) ? 3'd2 : 3'd4;
    wire [2:0]  take  = (l4rem >= {13'd0, room}) ? room : l4rem[2:0];
    wire [15:0] s_lo  = (e == 4'd8) ? 16'd0
                      : {(take >= 3'd1) ? b0 : 8'd0, (take >= 3'd2) ? b1 : 8'd0};
    wire [15:0] s_hi  = (e == 4'd8) ? {(take >= 3'd1) ? b2 : 8'd0, (take >= 3'd2) ? b3 : 8'd0}
                      : {(take >= 3'd3) ? b2 : 8'd0, (take >= 3'd4) ? b3 : 8'd0};

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            e <= 4'd0; ipacc <= 20'd0; l4acc <= 27'd0; totlen <= 16'd0; l4rem <= 16'd0;
            vlan <= 1'b0; is_ip4 <= 1'b0; l4_tcp <= 1'b0; l4_udp <= 1'b0; frag <= 1'b0;
            udp_zero <= 1'b0; ptp <= 1'b0; ptp_msg <= 4'd0; ptp_seq <= 16'd0;
        end else if (clr) begin
            e <= 4'd0; ipacc <= 20'd0; l4acc <= 27'd0; totlen <= 16'd0; l4rem <= 16'd0;
            vlan <= 1'b0; is_ip4 <= 1'b0; l4_tcp <= 1'b0; l4_udp <= 1'b0; frag <= 1'b0;
            udp_zero <= 1'b0; ptp <= 1'b0;
        end else if (v) begin
            if (e != 4'd15) e <= e + 4'd1;
            case (e)
            4'd3: begin
                if (!vlan && lo == 16'h8100) begin
                    vlan <= 1'b1; e <= 4'd3;                // the tag; look at the next word
                end else begin
                    is_ip4  <= (lo == 16'h0800) & (b2 == 8'h45);
                    ptp     <= (lo == 16'h88F7);
                    ptp_msg <= b2[3:0];
                    ipacc   <= {4'd0, hi};
                end
            end
            4'd4: begin totlen <= lo; ipacc <= ipacc + {4'd0, lo} + {4'd0, hi}; end
            4'd5: begin
                frag   <= (lo[13:0] != 14'd0);              // more fragments, or not the first
                l4_tcp <= (b3 == 8'd6); l4_udp <= (b3 == 8'd17);
                ipacc  <= ipacc + {4'd0, lo} + {4'd0, hi};
                l4acc  <= {19'd0, b3};                      // pseudo header: protocol
            end
            4'd6: begin
                ipacc <= ipacc + {4'd0, lo} + {4'd0, hi};
                l4acc <= l4acc + {11'd0, hi} + {11'd0, totlen - 16'd20};   // source, length
                l4rem <= (totlen >= 16'd20) ? totlen - 16'd20 : 16'd0;
            end
            4'd7: begin
                ipacc <= ipacc + {4'd0, lo} + {4'd0, hi};
                l4acc <= l4acc + {11'd0, lo} + {11'd0, hi};
            end
            4'd8: begin
                ipacc <= ipacc + {4'd0, lo};
                l4acc <= l4acc + {11'd0, lo} + {11'd0, s_hi};
                l4rem <= l4rem - {13'd0, take};
            end
            default: begin
                l4acc <= l4acc + {11'd0, s_lo} + {11'd0, s_hi};
                l4rem <= l4rem - {13'd0, take};
                if (e == 4'd10) udp_zero <= (lo == 16'd0);
                if (e == 4'd11) ptp_seq <= lo;
            end
            endcase
        end

    // fold the carries back in (twice: the first fold can carry again)
    wire [16:0] ipf = {1'b0, ipacc[15:0]} + {13'd0, ipacc[19:16]};
    assign ip_sum   = ipf[15:0] + {15'd0, ipf[16]};
    wire [16:0] l4f = {1'b0, l4acc[15:0]} + {6'd0, l4acc[26:16]};
    assign l4_sum   = l4f[15:0] + {15'd0, l4f[16]};
    assign l4_done  = (e >= 4'd9) & (l4rem == 16'd0);
    wire [15:0] nl  = totlen + (vlan ? 16'd18 : 16'd14);
    assign need_len = (nl > 16'd2047) ? 11'd2047 : nl[10:0];
endmodule
`default_nettype wire
