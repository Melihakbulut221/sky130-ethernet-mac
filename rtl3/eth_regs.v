// Register block: configuration, interrupt, MDIO access, statistics.
//
// 8-bit data, 8-bit address. A write happens in the cycle with cfg_we; cfg_rdata shows the
// register selected by cfg_addr one cycle later (the top level wraps this into APB).
// The timestamp unit (60h-8Fh, ptp.v) and the time-aware shaper (90h-AFh, qbv.v) decode
// their own addresses.
//
//   00-05  station address 0, byte 0 is the first byte on the wire
//   06     CTRL0  [0] TX enable  [1] RX enable  [2] promiscuous  [3] all multicast
//                 [4] hash filter enable  [5] half duplex  [6] gigabit (GMII, 8-bit data)
//   07     CTRL1  [0] obey received PAUSE frames  [1] send PAUSE frames
//                 [2] write 1: clear all counters
//   08     IRQ status, write 1 to clear:
//                 [0] frame received     [1] frame sent        [2] transmit frame dropped
//                 [3] receive error      [4] receive buffer overflow
//                 [5] MDIO finished      [6] PAUSE frame received  [7] a counter is half full
//   09     IRQ mask (1 = drives the irq pin)
//   0A,0B  PAUSE watermarks of the receive buffer, high and low, in units of 8 bytes
//   0C     MDIO PHY address        0D  MDIO register address
//   0E,0F  MDIO write data low, high
//   10     MDIO command: write [0] start read, [1] start write; read [0] busy
//   11,12  MDIO read data low, high
//   13,14  fill level of the receive and of the transmit buffer, in units of 16 bytes
//   15     [2:0] enable for the exact addresses 1 to 3
//   16     IRQ status 2, write 1 to clear:
//                 [0] a timestamp has been stored (see 6Dh)
//                 [1] the link partner entered or left low power idle
//   17     IRQ mask 2
//   18-1D  exact address 1      20-25  exact address 2      28-2D  exact address 3
//   30-37  multicast hash table, bit (addr-30h)*8+n
//   38     Energy Efficient Ethernet: [0] enable low power idle on transmit
//                 read only: [4] transmitter is in low power idle  [5] receiver sees it
//   39     idle time before low power idle, in units of 64 byte times (0 = never)
//   3A     wake time before the next frame, in units of 16 byte times
//          (100BASE-TX needs 30 us = 24, 1000BASE-T 16.5 us = 129)
//   40-55  statistics, 16 bit each, low byte at the even address; saturating. The high byte
//          is captured while the low byte is selected, so read low first, then high.
//          40 frames sent           42 transmit frames dropped   44 collisions
//          46 PAUSE frames sent     48 frames received           4A CRC errors
//          4C length errors         4E symbol errors (RX_ER)     50 dropped, buffer full
//          52 PAUSE frames received 54 alignment errors
//   7F     version
`default_nettype none
module eth_regs #(
    parameter [7:0] VERSION = 8'h30
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire [7:0]   cfg_addr,
    input  wire [7:0]   cfg_wdata,
    input  wire         cfg_we,
    input  wire         cfg_rd,        // a read of this block starts (APB setup phase)
    output reg  [7:0]   cfg_rdata,
    output wire         irq,

    output reg  [47:0]  mac_addr,
    output reg  [143:0] ex_addr,
    output reg  [2:0]   ex_en,
    output reg  [63:0]  hash,
    output reg  [6:0]   ctrl0,
    output reg  [1:0]   ctrl1,
    output reg  [7:0]   wm_hi,
    output reg  [7:0]   wm_lo,

    output reg  [4:0]   md_phy,
    output reg  [4:0]   md_reg,
    output reg  [15:0]  md_wdata,
    output reg          md_start_rd,
    output reg          md_start_wr,
    input  wire [15:0]  md_rdata,
    input  wire         md_busy,

    input  wire [9:0]   rx_level,
    input  wire [9:0]   tx_level,
    input  wire [10:0]  ev,         // event pulses, in the order of the counters

    output reg          eee_en,
    output reg  [7:0]   lpi_idle,
    output reg  [7:0]   lpi_wake,
    input  wire         lpi_tx,     // synchronized levels
    input  wire         lpi_rx,
    input  wire         ev_ts       // pulse: a timestamp has been stored
);
    localparam NC = 11;

    reg [7:0]  irq_stat, irq_mask;
    reg [1:0]  irq2_stat, irq2_mask;
    reg        lpi_rx_d;
    reg [16*NC-1:0] cnt;
    reg [7:0]  hi_shadow;
    reg        md_busy_d;
    reg        cnt_clr;

    wire [3:0] cidx    = cfg_addr[4:1];
    wire       csel    = (cfg_addr[7:5] == 3'b010) && (cidx < NC);
    wire [15:0] csel_v = cnt[16*cidx +: 16];

    // interrupt sources
    wire rx_err_ev = ev[5] | ev[6] | ev[7] | ev[10];
    reg  half_full;
    integer k;
    always @* begin
        half_full = 1'b0;
        for (k = 0; k < NC; k = k + 1) half_full = half_full | cnt[16*k + 15];
    end
    reg half_full_d;
    wire [7:0] irq_set = {half_full & ~half_full_d, ev[9], md_busy_d & ~md_busy, ev[8],
                          rx_err_ev, ev[1], ev[0], ev[4]};
    wire [1:0] irq2_set = {lpi_rx ^ lpi_rx_d, ev_ts};
    assign irq = (|(irq_stat & irq_mask)) | (|(irq2_stat & irq2_mask));

    integer i;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            mac_addr <= 48'h02_00_00_00_00_01; ex_addr <= 144'd0; ex_en <= 3'd0; hash <= 64'd0;
            ctrl0 <= 7'd0; ctrl1 <= 2'd0; wm_hi <= 8'd192; wm_lo <= 8'd64;
            md_phy <= 5'd0; md_reg <= 5'd0; md_wdata <= 16'd0;
            md_start_rd <= 1'b0; md_start_wr <= 1'b0; md_busy_d <= 1'b0;
            irq_stat <= 8'd0; irq_mask <= 8'd0; hi_shadow <= 8'd0; cnt_clr <= 1'b0;
            half_full_d <= 1'b0; cfg_rdata <= 8'd0;
            irq2_stat <= 2'd0; irq2_mask <= 2'd0; lpi_rx_d <= 1'b0;
            eee_en <= 1'b0; lpi_idle <= 8'd32; lpi_wake <= 8'd24;
            cnt <= {16*NC{1'b0}};
        end else begin
            md_start_rd <= 1'b0; md_start_wr <= 1'b0; cnt_clr <= 1'b0;
            md_busy_d <= md_busy; half_full_d <= half_full;

            for (i = 0; i < NC; i = i + 1)
                if (cnt_clr)                                    cnt[16*i +: 16] <= 16'd0;
                else if (ev[i] && cnt[16*i +: 16] != 16'hFFFF)  cnt[16*i +: 16] <= cnt[16*i +: 16] + 16'd1;

            irq_stat <= irq_stat | irq_set;
            irq2_stat <= irq2_stat | irq2_set; lpi_rx_d <= lpi_rx;

            if (cfg_we) begin
                casez (cfg_addr)
                    8'h00: mac_addr[47:40] <= cfg_wdata;
                    8'h01: mac_addr[39:32] <= cfg_wdata;
                    8'h02: mac_addr[31:24] <= cfg_wdata;
                    8'h03: mac_addr[23:16] <= cfg_wdata;
                    8'h04: mac_addr[15:8]  <= cfg_wdata;
                    8'h05: mac_addr[7:0]   <= cfg_wdata;
                    8'h06: ctrl0           <= cfg_wdata[6:0];
                    8'h07: begin ctrl1 <= cfg_wdata[1:0]; cnt_clr <= cfg_wdata[2]; end
                    8'h08: irq_stat        <= (irq_stat & ~cfg_wdata) | irq_set;
                    8'h09: irq_mask        <= cfg_wdata;
                    8'h0A: wm_hi           <= cfg_wdata;
                    8'h0B: wm_lo           <= cfg_wdata;
                    8'h0C: md_phy          <= cfg_wdata[4:0];
                    8'h0D: md_reg          <= cfg_wdata[4:0];
                    8'h0E: md_wdata[7:0]   <= cfg_wdata;
                    8'h0F: md_wdata[15:8]  <= cfg_wdata;
                    8'h10: begin md_start_rd <= cfg_wdata[0]; md_start_wr <= cfg_wdata[1] & ~cfg_wdata[0]; end
                    8'h15: ex_en           <= cfg_wdata[2:0];
                    8'h16: irq2_stat       <= (irq2_stat & ~cfg_wdata[1:0]) | irq2_set;
                    8'h17: irq2_mask       <= cfg_wdata[1:0];
                    8'h38: eee_en          <= cfg_wdata[0];
                    8'h39: lpi_idle        <= cfg_wdata;
                    8'h3A: lpi_wake        <= cfg_wdata;
                    default: ;
                endcase
                // exact addresses 1..3 at 18h, 20h, 28h: byte 0 is the first on the wire
                for (i = 0; i < 3; i = i + 1)
                    if (cfg_addr[7:3] == (5'd3 + i) && cfg_addr[2:0] < 3'd6)
                        ex_addr[48*i + 8*(5 - cfg_addr[2:0]) +: 8] <= cfg_wdata;
                if (cfg_addr[7:3] == 5'b00110)
                    hash[8*cfg_addr[2:0] +: 8] <= cfg_wdata;
            end

            // read: registered, one cycle after the address
            if (cfg_rd && csel && !cfg_addr[0]) hi_shadow <= csel_v[15:8];
            cfg_rdata <= 8'd0;
            casez (cfg_addr)
                8'h00: cfg_rdata <= mac_addr[47:40];
                8'h01: cfg_rdata <= mac_addr[39:32];
                8'h02: cfg_rdata <= mac_addr[31:24];
                8'h03: cfg_rdata <= mac_addr[23:16];
                8'h04: cfg_rdata <= mac_addr[15:8];
                8'h05: cfg_rdata <= mac_addr[7:0];
                8'h06: cfg_rdata <= {1'b0, ctrl0};
                8'h07: cfg_rdata <= {6'd0, ctrl1};
                8'h08: cfg_rdata <= irq_stat;
                8'h09: cfg_rdata <= irq_mask;
                8'h0A: cfg_rdata <= wm_hi;
                8'h0B: cfg_rdata <= wm_lo;
                8'h0C: cfg_rdata <= {3'd0, md_phy};
                8'h0D: cfg_rdata <= {3'd0, md_reg};
                8'h0E: cfg_rdata <= md_wdata[7:0];
                8'h0F: cfg_rdata <= md_wdata[15:8];
                8'h10: cfg_rdata <= {7'd0, md_busy};
                8'h11: cfg_rdata <= md_rdata[7:0];
                8'h12: cfg_rdata <= md_rdata[15:8];
                8'h13: cfg_rdata <= rx_level[9:2];
                8'h14: cfg_rdata <= tx_level[9:2];
                8'h15: cfg_rdata <= {5'd0, ex_en};
                8'h16: cfg_rdata <= {6'd0, irq2_stat};
                8'h17: cfg_rdata <= {6'd0, irq2_mask};
                8'h38: cfg_rdata <= {2'd0, lpi_rx, lpi_tx, 3'd0, eee_en};
                8'h39: cfg_rdata <= lpi_idle;
                8'h3A: cfg_rdata <= lpi_wake;
                8'b0001_1???, 8'b0010_0???, 8'b0010_1???:
                    if (cfg_addr[2:0] < 3'd6)
                        cfg_rdata <= ex_addr[48*(cfg_addr[5:3] - 3'd3) + 8*(5 - cfg_addr[2:0]) +: 8];
                8'b0011_0???: cfg_rdata <= hash[8*cfg_addr[2:0] +: 8];
                8'b010?_????: if (csel) cfg_rdata <= cfg_addr[0] ? hi_shadow : csel_v[7:0];
                8'h7F: cfg_rdata <= VERSION;
                default: ;
            endcase
        end
endmodule
`default_nettype wire
