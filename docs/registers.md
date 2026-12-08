# Register map (version 3)

8-bit registers at 8-bit addresses, on APB (`paddr`, `psel`, `penable`, `pwrite`, `pwdata`,
`prdata`; no wait states, no error response). Multi-byte values are little endian: the lowest
address holds the least significant byte. Reset values are zero unless given.

Version 2 ([rtl/](../rtl)) has the same map from 00h to 55h without 16h, 17h and 38h–3Ah, on a
simpler bus (`cfg_addr`, `cfg_wdata`, `cfg_we`, `cfg_rdata`); its version register reads 20h.

## MAC (rtl3/eth_regs.v)

| Addr | Name | Bits |
|---|---|---|
| 00–05 | station address | byte 0 is the first byte on the wire |
| 06 | CTRL0 | [0] TX enable, [1] RX enable, [2] promiscuous, [3] accept all multicast, [4] hash filter enable, [5] half duplex, [6] gigabit (GMII, 8-bit data) |
| 07 | CTRL1 | [0] obey received PAUSE frames, [1] send PAUSE frames, [2] write 1: clear all counters |
| 08 | IRQ status | write 1 to clear. [0] frame received, [1] frame sent, [2] transmit frame dropped, [3] receive error, [4] receive buffer overflow, [5] MDIO finished, [6] PAUSE frame received, [7] a counter is half full |
| 09 | IRQ mask | 1 = the bit drives the `irq` pin |
| 0A, 0B | PAUSE watermarks | high and low fill level of the receive buffer, in units of 8 bytes |
| 0C, 0D | MDIO address | PHY address, register address |
| 0E, 0F | MDIO write data | low, high |
| 10 | MDIO command | write [0] start read, [1] start write; read [0] busy |
| 11, 12 | MDIO read data | low, high |
| 13, 14 | buffer levels | receive, transmit; units of 16 bytes |
| 15 | exact address enable | [2:0] for the exact addresses 1 to 3 |
| 16 | IRQ status 2 | write 1 to clear. [0] a timestamp has been stored, [1] the link partner entered or left low power idle |
| 17 | IRQ mask 2 | |
| 18–1D, 20–25, 28–2D | exact addresses 1, 2, 3 | accepted in addition to the station address |
| 30–37 | multicast hash table | 64 bits; index = upper six bits of the CRC-32 of the destination address |
| 38 | EEE | [0] enable low power idle on transmit; read only: [4] transmitter is in low power idle, [5] receiver sees low power idle |
| 39 | LPI idle time | idle time before low power idle, units of 64 byte times, reset 32, 0 = never |
| 3A | LPI wake time | time between leaving low power idle and the next frame, units of 16 byte times, reset 24 (30 µs at 100 Mbit/s; 1000BASE-T needs 129) |
| 40–55 | statistics | eleven 16-bit saturating counters, low byte at the even address. Read low, then high: the high byte is captured when the low byte is read. |
| 7F | version | 30h |

Counters: 40 frames sent, 42 transmit frames dropped, 44 collisions, 46 PAUSE frames sent,
48 frames received, 4A CRC errors, 4C length errors, 4E symbol errors (RX_ER), 50 dropped because
the buffer was full, 52 PAUSE frames received, 54 alignment errors.

## IEEE 1588 clock and timestamps (rtl3/ptp.v)

| Addr | Name | Bits |
|---|---|---|
| 60–63 | seconds | write: value for "set"; read: value of the last "capture" |
| 64–67 | nanoseconds | same |
| 68–6B | addend | nanoseconds added per host clock cycle, 8.24 fixed point; reset 20.0 (50 MHz). One step is 2^-24 ns per cycle, about 3 parts per billion. Write the least significant byte first: the new value takes effect as a whole when 6B is written |
| 6C | command | [0] capture the clock into 60–67, [1] set the clock from 60–67 |
| 6D | status | write 1 to clear. [0] receive timestamp valid, [1] transmit timestamp valid. A valid timestamp is not overwritten |
| 70–73, 74–77 | receive timestamp | seconds, nanoseconds: start-of-frame delimiter of the last accepted PTP event message |
| 78, 79 | receive sequence number | from that PTP message |
| 7A | receive message type | [3:0] |
| 80–83, 84–87 | transmit timestamp | seconds, nanoseconds: start-of-frame delimiter of the last frame sent with `s_axis_tuser[1]` |

`pps` is high for the first 100 ms of every second of this clock.

## Time-aware shaper, 802.1Qbv (rtl3/qbv.v)

| Addr | Name | Bits |
|---|---|---|
| 90 | control | [0] enable (all gates open while 0), [1] the link runs at 10 Mbit/s; read [7] the list is running |
| 91 | list length | [1:0] number of entries minus one |
| 92, 93 | guard time | ns added to the frame time before the fit check; reset 2000 |
| A0+4n | entry n (n = 0…3) | byte 0: gate bits, [0] queue 0 (normal), [1] queue 1 (express); bytes 1–3: duration in ns |

The list starts, and restarts, at every full second of the PTP clock, so the durations should add
up to a divisor of one second. After enabling, all gates stay open until the next full second.
A queue starts a frame only if the whole frame, with preamble and inter-frame gap, ends before the
current entry does.

## Data interfaces (rtl3/eth_mac_top.v)

Both are AXI4-Stream with 32-bit data, first byte of the frame in `tdata[7:0]`, `tkeep` all ones
except on the last word. A frame runs from the destination address to the last payload byte: the
MAC adds preamble, padding and FCS on transmit and removes preamble and FCS on receive.

| `s_axis_tuser` (with the first word) | |
|---|---|
| [0] | express queue (frames up to 500 bytes, sent before the normal queue) |
| [1] | keep a transmit timestamp for this frame |
| [2] | fill in the IPv4 header checksum and the TCP/UDP checksum (the fields must be zero) |

| `m_axis_tuser` (whole frame) | |
|---|---|
| [0], [1] | broadcast, multicast |
| [2] | VLAN tagged (0x8100) |
| [3] | PTP over Ethernet (0x88F7) |
| [4], [5] | IPv4 header checksum checked, and correct |
| [6], [7] | TCP/UDP checksum checked, and correct |

Checksums are handled for IPv4 with a 20-byte header (no options), unfragmented, with or without one
VLAN tag. A UDP checksum of zero is reported as not checked.
