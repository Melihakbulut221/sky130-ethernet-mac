# Design notes

Three versions of the MAC live in this repository. Each one is a complete design with its own
test bench and layout; the later ones build on the earlier ones.

| | Version 1.1 | Version 2 | Version 3 |
|---|---|---|---|
| Source | [v1/](../v1) | [rtl/](../rtl) | [rtl3/](../rtl3) |
| Speed | 10/100 Mbit/s, MII | 10/100/1000 Mbit/s, MII + GMII | same |
| Duplex | full | full and half (half at 10/100) | same |
| Buffering | two 16-byte FIFOs | two 2 KB SRAM frame buffers, store and forward | same, transmit SRAM split into two queues |
| Host data | 8-bit stream | 8-bit stream | AXI4-Stream, 32 bit |
| Host registers | simple bus | simple bus | APB |
| Flow control | none | 802.3x PAUSE, both directions | same |
| Address filter | own, broadcast, all multicast | + 3 exact addresses, 64-bit hash | same |
| Statistics | two 8-bit counters | eleven 16-bit counters, interrupt | same |
| VLAN | length limit only | length limit only | tag recognised, 1522-byte frames |
| Time | none | none | IEEE 1588 clock, RX/TX timestamps, PPS |
| Scheduling | none | none | two queues, strict priority, 802.1Qbv gate list |
| Offload | none | none | IPv4 / TCP / UDP checksum, both directions |
| Low power | none | none | 802.3az low power idle signalling |
| Test | scan chain | scan chains, one per clock | same |

## Version 2: the product-level MAC

```
 host clock (clk, 50 MHz)                                        PHY clocks
 tx_data -> tx_path -> TX frame buffer (SRAM) -> small FIFO -> mac_tx -> TXD
 rx_data <- rx_path <- RX frame buffer (SRAM) <- small FIFO <- mac_rx <- rx_io <- RXD
 cfg bus -> eth_regs (registers, counters, interrupt) -> mdio_master -> MDC / MDIO
```

**Frame buffers.** Each direction has one `sky130_sram_2kbyte_1rw1r_32x512_8` macro (512 words of
32 bits) managed by [frame_buf.v](../rtl/frame_buf.v): a frame is written behind a header word and
becomes visible to the reader only when it is committed. On transmit this means a frame starts on
the wire only when the host has delivered all of it, so there is no underrun. On receive the frame
is committed only when the CRC, the length and the address filter are fine; everything else is
thrown away without the host ever seeing a byte of it. Both memories run on the host clock. The
MAC clocks are crossed with small Gray-pointer FIFOs that carry 32-bit words.

**PAUSE.** A received PAUSE frame (01-80-C2-00-00-01 or the station address, type 8808, opcode 1,
good CRC) stops the transmitter after the frame in progress for the given number of 512-bit
times. In the other direction the receive buffer fill level is compared with two watermarks; the
MAC sends a PAUSE frame with time FFFFh above the upper one and one with time 0 below the lower.

**Half duplex.** Carrier sense deferral, collision detection, jam, truncated binary exponential
backoff from a 16-bit LFSR, 16 attempts, late collision detection. The frame stays in the buffer
until the MAC reports the outcome, so a retransmission is a rewind of the read pointer. Half duplex
at 1000 Mbit/s (carrier extension, bursting) is not implemented.

**Gigabit.** `mac_tx` and `mac_rx` work on bytes; at 10/100 a byte takes two clock cycles, at 1000
one. The transmit clock is selected by a clock multiplexer cell between the MII TX_CLK and the
125 MHz reference, which also leaves the chip as GTX_CLK.

**Receive pins.** GMII gives the receiver a window of only 2 ns around the clock edge; after
clock uncertainty, setup and hold time about 1.3 ns are left, and every gate delay changes by a
factor of three between the fast and the slow corner. The pins are therefore sampled by
flip-flops on a clock path of their own that is as short as possible (three buffers from the
RX_CLK pin), and the data is delayed by a chain of eight cells of the same buffer type, so that
data and clock move together ([rx_io in eth_util.v](../rtl/eth_util.v)). Clock tree synthesis
would pad that clock path until it is as long as the tree of the receive logic; a step of the
flow removes the padding again
([remove_delaybufs.py](../flow/librelane_plugin_eth/remove_delaybufs.py)). A second stage on the
falling edge passes the samples to the receive logic.

**Timing at 125 MHz.** At the slow corner (100 °C, 1.60 V) a gate of this library takes 0.3 to
0.5 ns and a flip-flop 0.9 ns from clock to output, so about ten gates fit into the 8 ns cycle.
The gigabit paths are built for that: the transmit data path has two register stages; the
address filter compares each address byte as it arrives, with the byte to compare selected one
byte ahead, and looks the hash bit up one byte before the verdict; the slot and pause timers
count down in two steps (low half, then high half); the FIFOs between the clock domains have a
registered output, and their read side works out both possible next states (pointer kept,
pointer advanced) from flip-flops and lets the read request only select between them (the
selecting multiplexers are library cells placed by hand in
[async_fifo.v](../rtl/async_fifo.v), because synthesis otherwise folds the late request back
into the compare logic); and each reset synchronizer drives the domain through two flip-flops, one
for the MAC block and one for the FIFOs.

**Timing repair in the flow.** Five things in [flow/](../flow) exist only because of the
gigabit timing. Design repair may not use delay gates as buffers. Hold repair may not use the
largest delay gates: one of them on the output of a flip-flop costs every long path from that
flip-flop more than a nanosecond at the slow corner. Placement and routing work on slightly
tighter constraints than sign-off ([eth_pnr.sdc](../flow/eth_pnr.sdc)), because the repair
steps see estimated wires. A step after the post-CTS repair deletes chains of
single-fanout buffers ([collapse_buffer_chains.py](../flow/librelane_plugin_eth/collapse_buffer_chains.py)):
with the large setup margin of version 3 the repair once left sixteen minimum-size buffers in
a row in the pause timer, 2.5 ns at the slow corner. And the reset nets of the two 125 MHz
domains get their buffers from a step of their own
([balance_reset_trees.py](../flow/librelane_plugin_eth/balance_reset_trees.py)). A
synchronized reset has to reach every flip-flop of its domain within one clock cycle of the
synchronizer. Design repair buffers a net with many loads by walking along its route, which
gives a chain with a few loads on every buffer; in one run of version 2 the reset of the
FIFO flip-flops in the transmit domain went through 22 buffers, 8.1 ns at the slow corner,
for 93 flip-flops. The step deletes those buffers and builds a tree instead: the pins are
grouped by position, at most eight to a buffer, and the same is done with the buffers until
one is left, so every flip-flop of a net is the same number of buffers, two or three, away
from the synchronizer.

Version 3 needs a sixth: a correction step for the scan chain
([pad_scan_inputs.py](../flow/librelane_plugin_eth/pad_scan_inputs.py)). A scan chain connects
the output of one flip-flop straight to the scan input of the next, so the hold check of a
link depends only on the clock skew between the two. The hold repair fixes these links on
estimated wires, with 0.2 ns of margin. In the first routed layout of the current RTL three
links between flip-flops on different branches of the receive clock tree still missed the
check at the fast corner, by up to 0.05 ns. The step puts one delay cell in front of the scan
inputs listed in `SCAN_HOLD_PADS` of [config3.json](../flow/config3.json) (those three and
three more with less than 0.1 ns), before the timing repair that follows global routing; the
flow was run again from there on the saved state. The flip-flops are named by register, so
the list belongs to this RTL and has to be checked again after a change.

**Scan test.** One chain per clock (host, transmit, receive); `test_mode` puts the reset pin and
one clock on every flip-flop. The memories are not part of the scan test: in test mode their
outputs are replaced by four scan flip-flops each, and their address, data and enable inputs are
folded into flip-flops by exclusive-or, so that the logic on both sides stays testable. The
twenty flip-flops of the receive pin stage are not on a chain. No test patterns were generated;
the test bench shifts a pattern through every chain and checks the reset values.

**Limit.** The 8-bit host stream at 50 MHz moves at most 400 Mbit/s, so this version can receive
and send single gigabit frames and short bursts, but not a sustained gigabit stream. The buffer
space of a frame is freed only when the whole frame has been read. Version 3 removes both limits.

## Version 3: the modern features

```
 s_axis -> checksum insert -> queue 0 / queue 1 (TX SRAM) -> scheduler + gate list
                                         -> small FIFO -> word buffer -> mac_tx -> TXD
 m_axis <- RX frame buffer (SRAM) <- checksum check <- small FIFO <- mac_rx <- rx_io <- RXD
 APB: eth_regs, ptp (clock, timestamps), qbv (gate list), mdio_master
```

**Data and register buses.** AXI4-Stream with 32-bit data in both directions, 1.6 Gbit/s at
50 MHz, so the gigabit line rate is no longer limited by the host side. Registers are on APB. The
receive buffer frees its space word by word while the host reads, which lets maximum-size gigabit
frames follow each other at the minimum gap.

**VLAN.** A frame with type 8100h behind the addresses may be 1522 bytes long, and the checksum
and PTP parsers skip the tag. Tags are not inserted or removed.

**Two transmit queues.** `s_axis_tuser[0]` selects the queue with the first word of a frame. The
transmit SRAM is split: queue 0 gets 384 words and takes frames up to 1518 bytes (1522 with a
tag), queue 1 (express) gets 128 words and takes frames up to 500 bytes. Between frames the
scheduler picks queue 1 first.

**Time-aware shaper (802.1Qbv).** A list of up to four entries, each a pair of gate bits and a
duration in nanoseconds, runs in a loop on the PTP clock and restarts at every full second. A
queue starts a frame only while its gate is open and only if the whole frame, with preamble and
inter-frame gap, fits into what is left of the entry, so nothing reaches into the next window.

**IEEE 1588.** A seconds/nanoseconds clock with an 8.24 fixed-point addend (rate steps of about
3 parts per billion at 50 MHz), set and capture commands and a pulse-per-second output. Every
received frame is stamped when its start-of-frame delimiter passes the pins; the stamp of an
accepted PTP event message is kept with its sequence number and message type. On transmit the
stamp of a frame sent with `s_axis_tuser[1]` is kept. The clock runs on the host clock, so a
timestamp has up to one host clock cycle (20 ns) of jitter on top of a constant delay.

**Checksum offload.** [frame_parse.v](../rtl3/frame_parse.v) follows a frame in 32-bit words and
computes the IPv4 header sum and the TCP/UDP sum including the pseudo header (RFC 1071). On
receive the result is reported in `m_axis_tuser`. On transmit (`s_axis_tuser[2]`) the checksums
are written into the frame in the buffer before it is committed, using the byte write mask of the
SRAM. IPv4 with a 20-byte header, not fragmented, with or without one VLAN tag; no IPv6.

**Energy Efficient Ethernet.** After a programmable idle time the transmitter signals low power
idle to the PHY (TX_EN low, TX_ER high, TXD = 01) and holds off the next frame for the wake time
after leaving it. Low power idle from the link partner is detected and reported. The MAC does not
stop its own clocks.

**Timing at 125 MHz.** The gigabit logic is that of version 2, but the die is larger and the
MAC blocks sit up to a millimetre away from the small FIFOs that connect them to the host
side. Two paths that fit in version 2 then missed the 8 ns cycle at the slow corner, on wire
delay rather than logic depth, and each got a register stage in the RTL.

*Transmit.* `mac_tx` works on bytes and takes a new 32-bit word when the byte counter reaches
the number of valid bytes of the current word. That decision was the read request of the
FIFO: from the byte counter to the word at the FIFO output and back into the transmitter,
then to the read pointer and the 36 flip-flops of the FIFO's output register, 2.5 mm of wire
with ten buffers on it (2.9 ns). A two-word buffer ([fifo_stage in eth_util.v](../rtl3/eth_util.v))
now sits between the FIFO and the transmitter. It takes a word from the FIFO whenever its
second register is free, which one flip-flop decides, and the transmitter's request only
moves words inside the buffer. The data crosses from the FIFO flip-flop to flip-flop.

*Receive.* `mac_rx` collects four bytes into a word and writes either that word or the status
word of the frame to the FIFO. The choice was made by the state machine in the cycle of the
write, through one gate that ended up driving a 470 µm wire on its own (2.1 ns). The word is
now put together in a register of the receiver one cycle earlier (`xw`, `xwe`), so the write
data of the FIFO comes straight from flip-flops. A word reaches the FIFO one clock later than
before; the status word still follows the last data word of its frame.

Register map and bus signals: [registers.md](registers.md).
