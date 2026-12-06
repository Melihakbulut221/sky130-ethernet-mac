// MDIO (IEEE 802.3 clause 22) management master. MDC = clk / 32, free running.
// Data changes on the falling edge of MDC and is sampled on the rising edge.
`default_nettype none
module mdio_master (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start_rd,
    input  wire        start_wr,
    input  wire [4:0]  phy_addr,
    input  wire [4:0]  reg_addr,
    input  wire [15:0] wdata,
    output reg  [15:0] rdata,
    output reg         busy,

    output wire        mdc,
    input  wire        mdio_i,
    output reg         mdio_o,
    output reg         mdio_oe
);
    reg [4:0]  div;
    reg [63:0] sh;
    reg [6:0]  bitcnt;      // bits already put on the wire
    reg        is_rd;
    wire       mdio_s;

    sync2 u_sync (.clk(clk), .rst_n(rst_n), .d(mdio_i), .q(mdio_s));

    assign mdc = div[4];
    wire fall = (div == 5'd31);
    wire rise = (div == 5'd15);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            div <= 5'd0; sh <= 64'd0; bitcnt <= 7'd0; is_rd <= 1'b0;
            rdata <= 16'd0; busy <= 1'b0; mdio_o <= 1'b1; mdio_oe <= 1'b0;
        end else begin
            div <= div + 5'd1;
            if (!busy) begin
                mdio_oe <= 1'b0;
                if (start_rd | start_wr) begin
                    busy   <= 1'b1;
                    is_rd  <= start_rd;
                    bitcnt <= 7'd0;
                    //     preamble       ST     OP                        PHY       REG       TA     data
                    sh <= {32'hFFFFFFFF, 2'b01, (start_rd ? 2'b10 : 2'b01), phy_addr, reg_addr, 2'b10, wdata};
                end
            end else begin
                if (fall) begin
                    if (bitcnt == 7'd64) begin
                        busy <= 1'b0; mdio_oe <= 1'b0;
                    end else begin
                        mdio_o  <= sh[63];
                        sh      <= {sh[62:0], 1'b1};
                        mdio_oe <= ~is_rd | (bitcnt < 7'd46);   // release for TA + data on a read
                        bitcnt  <= bitcnt + 7'd1;
                    end
                end
                if (rise && is_rd && bitcnt > 7'd48)
                    rdata <= {rdata[14:0], mdio_s};
            end
        end
endmodule
`default_nettype wire
