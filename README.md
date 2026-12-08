# sky130-ethernet-mac

Ethernet MAC designs taken from Verilog to a routed layout (GDS) on the open SkyWater 130 nm
process (SKY130) with the open LibreLane flow. The repository holds three versions, each a
complete design with its own test bench, layout and sign-off reports:

| | Version 1.1 | Version 2 | Version 3 |
|---|---|---|---|
| In one line | 10/100 MAC, cleaned up and made testable | product-level MAC | modern features on top |
| Speed, interface | 10/100 Mbit/s, MII | 10/100/1000 Mbit/s, MII + GMII | same |
| Duplex | full | full and half (half at 10/100) | same |
| Buffering | two 16-byte FIFOs | two 2 KB SRAM frame buffers, store and forward | same, two transmit queues |
| Flow control | none | 802.3x PAUSE, both directions | same |
| Address filter | own, broadcast, all multicast | + 3 exact addresses, 64-bit hash | same |
| Statistics | two 8-bit counters | eleven 16-bit counters, interrupt | same |
| Host buses | 8-bit stream, simple register bus | same | AXI4-Stream (32 bit), APB |
| Time | none | none | IEEE 1588 clock, RX/TX timestamps, PPS |
| Scheduling | none | none | two queues, strict priority, 802.1Qbv gates |
| Offload | none | none | IPv4 / TCP / UDP checksum, both directions |
| VLAN, low power | none | none | 1522-byte tagged frames, 802.3az signalling |
| Test | scan chains | scan chains | scan chains, test patterns with measured fault coverage |
| Also built as | chip with pad ring | | |
| Source | [v1/](v1) | [rtl/](rtl) | [rtl3/](rtl3) |

**Not fabricated.** Every number here comes from simulation and layout tools; there is no
silicon measurement. These are digital MACs only: the PHY (line driver, receiver, clock
recovery) is a separate chip on the MII / GMII pins.

![Version 3 layout by block](docs/img/layout_v3_blocks.png)

## Results

| | Version 1.1 | Version 1.1 with pad ring | Version 2 | Version 3 |
|---|---|---|---|---|
| Die | 0.11 mm² | 5.38 mm² | 1.34 mm² | 1.71 mm² |
| Standard cells | 5 626 | 14 619 | 31 218 | 66 560 |
| Flip-flops | 775 | 775 | 2 345 | 3 654 |
| SRAM macros | 0 | 0 | 2 | 2 |
| Worst setup slack, typical (25 °C, 1.80 V) | +8.72 ns | +6.96 ns | +0.86 ns | +0.90 ns |
| Worst setup slack, slow (100 °C, 1.60 V) | +3.41 ns | +0.39 ns | +0.09 ns | +0.14 ns |
| Worst setup slack, fast (−40 °C, 1.95 V) | +9.55 ns | +9.43 ns | +1.15 ns | +1.18 ns |
| Worst hold slack, typical | +0.38 ns | +0.19 ns | +0.26 ns | +0.21 ns |
| Worst hold slack, slow | +0.19 ns | +0.022 ns | +0.31 ns | +0.42 ns |
| Worst hold slack, fast | +0.20 ns | +0.22 ns | +0.09 ns | +0.05 ns |
| Paths that miss setup (slow corners / others) | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Paths that miss hold (all corners) | 0 | 0 | 0 | 0 |
| DRC: Magic / KLayout | 0 / 0 | 16 / 0 | 0 / 0 | 0 / 0 |
| LVS differences | 0 | 0 | 0 | 0 |
| Antenna violations | 0 | 0 | 0 | 0 |
| Power, typical corner | 8 mW | 127 mW | 70 mW | 129 mW |
| Wire length | 0.13 m | 0.35 m | 0.81 m | 1.70 m |

Sign-off is static timing at nine corners (typical, slow and fast process, each with three
wire-parasitic extractions), Magic and KLayout DRC, Netgen LVS and the antenna check, all from
LibreLane 3.0.17. The full reports are in [docs/reports/](docs/reports), the layouts in
[release/](release).

![Worst slack per corner](docs/img/slack_versions.png)

**Version 3 closes at all nine corners.** The worst setup slack is +0.14 ns at the slow
corner, at the GMII receive pins, where the window that the PHY leaves is the limit and not
the logic behind the pins. Between registers the tightest paths are the byte collection of
the receiver (+0.36 ns), the state machine of the transmitter (+0.49 ns) and the word buffer
in front of it (+0.61 ns). The GMII transmit pins have +0.47 ns, the host clock domain more
than 1 ns, and the release of the resets 3.3 ns. The worst hold slack is +0.05 ns, at the GMII
receive pins at the fast corner; between registers it is +0.21 ns. No net fails the antenna
check.

Three things were needed to get there.

- **Two register stages in the RTL.** The layout that followed the first three bug fixes
  missed the 8 ns cycle on 60 paths at the slow corner, the worst by 0.58 ns. Both failing
  groups were wire delay between the MAC blocks and the small FIFOs, which sit up to a
  millimetre apart on this die. The transmitter's decision to take the next word went to the
  FIFO and back within one cycle (2.5 mm of wire with ten buffers on it, 2.9 ns), and one
  gate of the receiver was left driving a 470 µm wire to the FIFO's write data on its own
  (2.1 ns). A two-word buffer now sits between the transmit FIFO and the transmitter, and the
  receiver puts the FIFO word together one cycle earlier in a register of its own
  ([docs/design.md](docs/design.md#version-3-the-modern-features)).
- **A delay cell on every scan link.** With that RTL the routed layout met setup at all
  corners, but three links of the scan chain (the output of one flip-flop straight into the
  scan input of the next) missed hold at the fast corner, the worst by 0.05 ns. Their two
  flip-flops hang on different branches of the receive clock tree, and the skew between the
  branches after routing was larger than the hold repair had estimated. Which links come out
  short differs from one layout to the next, so a flow step
  ([pad_scan_inputs.py](flow/librelane_plugin_eth/pad_scan_inputs.py)) now puts a delay cell
  in front of the scan input of every flip-flop on a chain: 3 634 cells that no functional
  path goes through. The flow runs once, without a list from an earlier run.
- **85 flip-flops placed by hand.** The placement of this flow minimizes wire length and
  knows nothing about timing. It put the new word buffer next to the FIFO, where its 36 data
  wires pull it, and the state machine that pops it up to 1.2 mm away. When the fourth bug
  fix made that state machine a little deeper, 41 paths between the two missed setup at the
  slow corner, the worst by 0.64 ns. A flow step
  ([place_registers.py](flow/librelane_plugin_eth/place_registers.py)) now fixes the two
  words of the buffer and the state and counter registers of the transmitter in a box
  above the receive memory before global placement and lets them go afterwards; the logic of the
  transmitter gathers around them. The same paths now have 0.6 ns or more.

## Version 1.1: the gaps of the first layout, closed

The first layout (version 1.0, whose complete run directory is still in `flow/runs/run1`) left
four things open. Sources and flow files of version 1.1 are in [v1/](v1).

- **Slew at the slow corner.** 30 pins were above the 0.75 ns transition target. Design
  repair now works to tighter targets (45 % of the slew limit, 30 % of the capacitance limit)
  and runs once more after global routing ([v1/flow/config.json](v1/flow/config.json)): 0 slew
  and 0 capacitance violations at all corners. The netlist of this version still has delay
  gates as fan-out buffers; taking them out of design repair came with version 2.
- **Hold margin.** Worst hold slack went from +0.06 ns to +0.19 ns.
- **Scan.** LibreLane has no scan step, so the plugin adds one: every flip-flop becomes its
  scan twin and is stitched into one chain per clock (394 + 83 + 298 flip-flops). A test
  bench shifts a pattern through every chain of the routed netlist and checks the reset
  values. No test patterns (ATPG) were generated.
- **Pad ring.** The same core inside a ring of 64 SKY130 I/O cells plus power pads, 2.32 mm on
  a side ([v1/rtl/eth_chip.v](v1/rtl/eth_chip.v), [v1/flow/chip.json](v1/flow/chip.json)).
  Timing is met through the pads at all corners (the host outputs get 2.5 ns of the cycle
  outside the chip instead of 6 ns, because clock pad, clock tree and output pad take 17 of
  the 20 ns at the slow corner).

![Chip with pad ring](docs/img/layout_chip_full.png)

What the pad-ring result does not cover: the DRC ran on the pad cells' abstract views in
Magic (16 markers on the pads' own n-well edge) and on the full layout in KLayout (0 errors);
LVS treats the pads as black boxes; there is no seal ring, no metal fill and no density
check; power-up sequencing of the I/O supplies was not looked at. At the slow corner 132
pins are above the slew target (most of them at the pads, worst 2.9 ns, which is past the
1.5 ns end of the library tables), 269 nets above the capacitance target and 182 above the
fan-out target; the flow also reports 66 illegal overlaps for this build
([summary](docs/reports/chip/summary.md)).

## Version 2: the product-level MAC

```
 host clock (clk, 50 MHz)                                        PHY clocks
 tx_data -> tx_path -> TX frame buffer (SRAM) -> small FIFO -> mac_tx -> TXD
 rx_data <- rx_path <- RX frame buffer (SRAM) <- small FIFO <- mac_rx <- rx_io <- RXD
 cfg bus -> eth_regs (registers, counters, interrupt) -> mdio_master -> MDC / MDIO
```

- **Frame buffers:** one `sky130_sram_2kbyte_1rw1r_32x512_8` macro per direction. A frame
  goes on the wire only when the host has delivered all of it, and reaches the host only when
  CRC, length and address filter are fine.
- **PAUSE:** received PAUSE frames stop the transmitter; the receive buffer's fill level
  makes the MAC send them.
- **Half duplex:** carrier sense, collision detection, jam, backoff, 16 attempts, late
  collisions. A retransmission is a rewind of the buffer's read pointer.
- **Gigabit:** GMII with a 125 MHz transmit clock that leaves the chip as GTX_CLK.
- **Filter and statistics:** three exact addresses and a 64-bit hash table besides the
  station address; eleven 16-bit counters; an interrupt pin with eight sources.

![Version 2 layout by block](docs/img/layout_v2_blocks.png)

Three things were needed to meet the gigabit timing, all described in
[docs/design.md](docs/design.md):

- **The receive pins.** GMII leaves 2 ns around the clock edge, and gate delays change by a
  factor of three between the fast and the slow corner. The pins are sampled on a clock path
  of three buffers, behind a data delay line of eight cells of the same buffer type; a flow
  step takes out the delay buffers that clock tree synthesis adds to that clock path. The
  window is met with +0.09 ns (setup, slow corner) and +0.09 ns (hold, fast corner).
- **Hold repair.** With the stock flow the hold repair inserted about 2 600 of the largest
  delay gates, many of them on the output of a flip-flop that also starts a long path, which
  cost that path 1.2 to 1.7 ns at the slow corner. Without the large delay gates, and with placement and routing
  running on slightly tighter constraints than sign-off, all nine corners close.
- **Reset trees.** A synchronized reset has to reach every flip-flop of its domain within one
  cycle. Design repair buffers a net with many loads as a chain along its route: in one run
  the reset of 93 flip-flops went through 22 buffers, 8.1 ns at the slow corner. A flow step
  ([balance_reset_trees.py](flow/librelane_plugin_eth/balance_reset_trees.py)) replaces those
  buffers by a balanced tree with at most eight loads per buffer; the reset release then has
  4.0 ns to spare.

## Version 3: the modern features

```
 s_axis -> checksum insert -> queue 0 / queue 1 (TX SRAM) -> scheduler + gate list
                                                    -> small FIFO -> mac_tx -> TXD
 m_axis <- RX frame buffer (SRAM) <- checksum check <- small FIFO <- mac_rx <- rx_io <- RXD
 APB: eth_regs, ptp (clock, timestamps), qbv (gate list), mdio_master
```

- **IEEE 1588:** seconds / nanoseconds clock with a fine rate adjustment, one timestamp
  register for received PTP-over-Ethernet messages (types 0 to 7; a stamp is held until
  software has read it) and one for transmitted frames that ask for a stamp, a
  pulse-per-second output.
- **Two transmit queues and 802.1Qbv:** the transmit SRAM is split into a normal and an
  express queue; a gate list of up to four entries on the PTP clock decides which queue may
  start a frame, and a frame starts only if it fits into what is left of its window.
- **Checksum offload:** IPv4 header and TCP / UDP checksums are verified on receive and
  written into the frame on transmit.
- **Buses:** AXI4-Stream with 32-bit data (1.6 Gbit/s at 50 MHz, so the host side no longer
  limits the gigabit rate) and APB for the registers.
- **VLAN and Energy Efficient Ethernet:** tagged frames up to 1522 bytes; low power idle
  signalling to the PHY after a programmable idle time, with the wake time before the next
  frame.

Register map: [docs/registers.md](docs/registers.md). Design notes: [docs/design.md](docs/design.md).

### Version 3 as a block for a larger chip

Version 3 is prepared as a hard macro: a block that is placed as it is in a system-on-chip
or in the user area of a shuttle harness. [docs/integration.md](docs/integration.md) is the
guide for that: files, pins, the timing the block was closed against, reset, the rules its
clock domain crossings rely on, the production test, and what is still open.
[release/v3/ip](release/v3/ip) holds what a chip flow needs besides the layout:

- the timing model of the block at each of the nine sign-off corners (`.lib`), the delay
  files for gate-level simulation (SDF: slow, typical, fast), the extracted wires (SPEF), the
  constraints and the extracted netlist for LVS;
- the production test patterns for the three scan chains with the expected responses, and
  the report of the fault simulation that measured them: 4 765 patterns detect
  98.28 % of the 208 890 stuck-at faults of the routed netlist, and 99.15 % of those for
  which a pattern exists under the test conditions.

What was done to the block for this, besides the fourth bug below:

- **The memory is no longer timed with typical numbers at the slow and fast corners.** The
  PDK has a timing model of the SRAM macro for the typical corner only. Slow and fast models
  are derived from it with the delay ratios of the standard cells between the corners
  ([flow/prepare_sram.py](flow/prepare_sram.py)): an estimate, not a characterization.
- **One pass through the flow.** Every scan link has a delay cell, so the hold check of the
  scan chains no longer needs a list from the previous run, and the transmit word buffer is
  placed by hand next to the state machine that uses it ([design notes](docs/design.md)).
- **The PTP rate is written atomically:** its four bytes take effect together with the last
  one.
- **Checks on the routed netlist that the earlier versions do not have:** scan patterns with
  fault simulation, simulation with the delays of the layout at the slow and the fast
  corner, and a structural check of every clock domain crossing.

## Verification

Each version has one self-checking test bench with a PHY model, a host model with random
back-pressure, and a CRC routine of its own for the expected frame check sequences (checked
against the standard value CBF43926h for "123456789").

| | Version 2 ([tb/tb_eth_mac.v](tb/tb_eth_mac.v)) | Version 3 ([tb/tb_eth_mac3.v](tb/tb_eth_mac3.v)) |
|---|---|---|
| Test groups | MII transmit and receive, store and forward, address filter, flow control, both directions at once, half duplex, GMII | the same plus transmit queues, checksum offload, PTP, time-aware shaper, low power idle |
| Frames on the wire | 102 sent, 2 PAUSE, 22 collision fragments | 335 sent, 2 PAUSE, 30 collision fragments |
| Frames to the host | 100 | 154 |
| Smallest transmit gap seen | 96 bit times | 96 bit times |
| Broken-RTL check | 42 of 48 broken designs caught | 87 of 87 broken designs caught |
| Routed netlist, same test | PASS, same frame counts | PASS, same frame counts |
| Scan test on the routed netlist | PASS: 1387 + 289 + 649 flip-flops, 4030 bits checked | PASS: 2555 + 389 + 690 flip-flops, 6480 bits checked |
| Scan patterns on the routed netlist | none | PASS: a sample of 7 of the 4 765 patterns, 25 850 bits compared; 5 of 5 forced faults detected |
| Routed netlist with the delays of the layout | not run | PASS at the slow and at the fast corner (short test at gigabit speed: 44 frames sent, 67 received); clock-to-pin delays within 0.01 ns of the timing report |

The broken-RTL check ([scripts/mutation_check.py](scripts/mutation_check.py)) builds one copy
of the design per deliberate bug (wrong CRC polynomial, short gap, hash bit looked up one byte
early, no backoff, wrong checksum position and so on) and counts how many make the test bench
fail. Logs: [version 2](docs/reports/v2/mutation_check.txt),
[version 3](docs/reports/v3/mutation_check.txt), [version 1.0](docs/mutation_check.txt).

The test bench of version 2 misses six broken designs. One ignores a collision that is first
seen while the last two bytes of a frame leave the pins: version 2 handles that case
imperfectly itself (see below), and its test bench forces a collision in the FCS, two bytes
earlier, but not there. The other five were added to the list together with the tests of
version 3 that catch them, and version 2 has no such tests: a slot time that is too short or
too long, giving up before the sixteenth attempt, a pause timer that does not borrow from its
high byte, and a frame counter that wraps at 64. Version 3 handles the collision at the end
of a frame, and its test bench moves a collision over the end of a frame clock by clock; five
of its broken designs are variations of that logic (collision missed, no jam behind a
collision in the last nibble, jam one byte late, jam too long, jam behind an idle clock).

The first run of the check on version 3 missed three designs, and two of them were gaps in the
test bench, now closed: nothing filled the receive buffer to exactly its last word, and no
test had a frame waiting in both transmit queues when both gates open. The third was not a
bug at all: writing a register in both phases of an APB transfer instead of only the second
writes the same value twice, so it is no longer on the list.

What the test bench of version 2 does not do, as the five misses show: pause times are
checked only for 40 and 100 quanta, so the borrow into the high byte of the pause timer never
runs in simulation; the half-duplex checks are one-sided (giving up early, or any
late-collision threshold between 31 and 73 bytes, would pass); and it never queues 64 short
frames at once. The test bench of version 3 closes these: a pause of 300 quanta, a collision
just before the end of the slot time (retried) and just after it (fatal), sixteen collisions
on one frame with a check that the MAC neither gives up earlier nor goes on, and 70 short
frames queued at once. In both, the frame counts in the table are printed, not asserted, and
18 of the 42 caught designs of version 2 (26 of the 87 of version 3) are caught by the
watchdog (the simulation hangs) rather than by a specific check.

## Bugs found by review

An independent review of the RTL after the first layouts of versions 2 and 3 found four
bugs. Three are fixed in the RTL and in the layouts of both versions; the fourth is fixed in
version 3 and still open in version 2. The first, the third and the fourth have tests that
fail on the old RTL. The second has one in version 3 only.

- **Fixed: the frame buffer overflowed when frames filled it exactly.** When the last data
  word of a frame brought the buffer to exactly its size, the commit of that frame made the
  fill level one word too large, the "room for data" flag came back, and the next frame
  overwrote the oldest unread one, which was then delivered as good (or sent with a valid
  FCS). Frames of 57 to 60 bytes take 16 words and every buffer size is a multiple of 16, so
  32 minimum-size received frames with a stalled host were enough. The flag is now
  `total < WORDS` instead of `total != WORDS` in `frame_buf.v`.
  [tb/tb_frame_buf.v](tb/tb_frame_buf.v) and tests in both test benches (frames that fill a
  buffer to its last word in each direction, then one or two more) cover it.
- **Fixed: the frame counter of the buffer had six bits.** 64 very short transmit frames
  queued at once (28 bytes or less in version 2) wrapped it to zero and the reader stopped.
  It has nine bits now, enough for a buffer full of the shortest frames. The test bench of
  version 3 queues 70 of them at once; that of version 2 does not.
- **Fixed: counter read on APB (version 3).** The high byte of a 16-bit statistics counter
  was latched whenever the address lines pointed at a counter, whether or not this
  peripheral was selected, so a transfer to another peripheral between the two byte reads
  could spoil the high byte. The latch now needs the select.
- **Fixed in version 3, open in version 2: a collision in the last two bytes of a frame**
  (half duplex). The frame is counted as a late collision and dropped, which is right, but
  in version 2 the 32-bit jam starts one byte time after the end of the frame instead of
  following it directly. The state machine of version 3 handles the two byte times in which
  the frame is still on its way to the pins: the jam follows the frame with TX_EN held high,
  and a collision that arrives when the pins are already idle leaves the frame as sent
  ([design notes](docs/design.md#version-3-the-modern-features)). The test moves the
  collision over the end of a frame clock by clock (twelve positions) and checks that the
  first six are jammed with exactly 32 bits, that the other six leave a complete frame, and
  that the counters agree with the line each time.

## What is not covered

- **No silicon.**
- **Clock domain crossings.** Frame data and events cross through Gray-pointer FIFOs and
  two-flop synchronizers. Configuration (station and exact addresses, hash table, mode bits,
  the EEE timers) goes from the host domain straight into the MAC clock domains and is
  excluded from timing; it may only be written while the MAC is disabled. For version 3 a
  script checks on the routed netlist that these three kinds are all there is
  ([report](docs/reports/v3/cdc_check.txt)); that is a check of the structure, not a formal
  proof of the protocols, and version 2 has no such check.
- **Host timing assumptions.** Sign-off uses a clock uncertainty of 0.25 ns and a derate of
  5 %. The other chip is assumed to hold the host inputs for 1.0 ns after the clock edge;
  the slow-corner hold numbers of versions 2 and 3 depend on that (without it the host
  inputs would miss hold by 0.6 to 0.7 ns).
- **Gigabit margins are thin.** Version 2 meets 125 MHz at the slow corner with 0.09 ns to
  spare, and the GMII receive window with 0.09 ns on either side, under a clock uncertainty
  of 0.25 ns. Version 3 has 0.14 ns of setup slack at the slow corner and 0.05 ns of hold
  slack at the fast corner, both at the GMII receive pins; between registers its smallest
  margins are 0.36 ns and 0.21 ns. The layouts of version 3 that were made on the way
  differed from one to the next by about half a nanosecond on paths whose registers the
  placer was free to move, so a placement of changed RTL can land on either side of zero
  again.
- **Hand placement belongs to this floorplan.** The box for the 85 flip-flops of the transmit
  word buffer and state machine of version 3 is given in micrometres in
  [flow/config3.json](flow/config3.json). Another die size or macro position needs another
  box.
- **SRAM timing model.** The macro comes with a typical-corner timing library only. Version 2
  uses that one at all nine corners. Version 3 uses scaled copies at the slow and fast
  corners (delays, transitions and setup times times 2.65 at the slow corner, everything
  times 0.68 at the fast one), which is an estimate from the standard cells, not a
  characterization of the memory. The slew limit of 0.04 ns in the library, which no cell of
  this library can meet, is replaced by 1.5 ns ([flow/prepare_sram.py](flow/prepare_sram.py)).
  LVS treats the macros as black boxes. In Magic DRC the macros are abstract views; KLayout
  DRC runs on the full layout.
- **Slew targets.** At the slow corner with worst-case wires 156 pins on 34 nets of version 2
  are above the 0.75 ns transition target (worst 1.43 ns; the library tables end at 1.5 ns)
  and 41 nets are above the capacitance target. In version 3 it is 429 pins on 65 nets (worst
  1.46 ns) and 103 nets. The setup and hold numbers above include those slews.
- **Scan.** Version 2 has the chains and a chain test, but no test patterns and no measured
  coverage. The patterns of version 3 target stuck-at faults only: there is no
  transition-delay test, so a delay defect on a 125 MHz path would only be caught by a
  functional test at speed. The twenty flip-flops of the receive pin stage are not on a
  chain. In test mode the SRAM outputs are replaced by four scan flip-flops per memory, and
  the memory inputs are folded into flip-flops, so the memories themselves are not tested,
  and there is no built-in memory test.
- **Gate-level simulation** of version 2 uses functional cell models with a unit delay of
  50 ps per cell, not the SDF. Version 3 is also simulated with the delays of the layout, at
  one slow and one fast corner, on a shortened test (gigabit traffic and the bus tests). The
  simulator does not evaluate the setup and hold checks of the cells; those are covered by
  the timing analysis only. The memories run with the delays of their simulation model
  there, not with those of the delay file.
- **Power grid.** The only voltage-drop number is the static estimate of the flow for the
  average power (version 3: 3 mV on the supply, 4 mV on ground, with an ideal supply at the
  straps of the block). There is no dynamic analysis and no electromigration check, and
  crosstalk between wires is covered only by the derate.
- **Version 2 host side.** The 8-bit stream at 50 MHz moves at most 400 Mbit/s: single
  gigabit frames and short bursts, not a sustained gigabit stream. Version 3 removes that.
- **Not implemented:** RGMII, half duplex at 1000 Mbit/s, VLAN tag insertion or removal,
  IPv6 and IP-option checksums, more than two queues or four gate-list entries. Timestamps
  are taken on the host clock, so they carry up to 20 ns of jitter.
- **Limits of the version 3 features.** The time-aware shaper checks that a frame fits into
  its window when the frame is handed to the MAC, with a programmable guard time (reset value
  2 µs). The MAC may still be busy with the previous frame and its gap, held by a PAUSE, or
  waking from low power idle, so "nothing reaches into the next window" holds only if the
  guard time covers that; the test bench has no frame that fits by less than the guard. PTP
  over UDP is not recognised.
- **Power** is the flow's estimate with default switching activity.

## Does Ethernet need SRAM?

The protocol does not; products almost always have some. Version 1.1 gets by with two 16-entry
flip-flop FIFOs, at the price that the host must keep up in real time and sees bad frames.
Store and forward, retransmission after a collision, PAUSE and checksum insertion all need the
whole frame in memory, which is what the two 2 KB macros of versions 2 and 3 are for. A longer
answer with numbers for 130 nm, in Turkish: [docs/ethernet_ve_sram.md](docs/ethernet_ve_sram.md).

## Repository

```
v1/         version 1.1: RTL, test bench, flow files for the core and for the chip with pad ring
rtl/  tb/   version 2 RTL and test benches (tb_eth_mac.v, tb_scan.v)
rtl3/       version 3 RTL (test benches tb/tb_eth_mac3.v, tb/tb_scan3.v)
flow/       LibreLane configuration (config.json: version 2, config3.json: version 3),
            constraints, and the plugin with the extra flow steps
scripts/    simulation, mutation check, fault simulation, CDC check, report and figure scripts
release/    GDS, DEF, LEF, netlist, SDF, metrics and scan chain order per version;
            release/v3/ip: timing models, delays, parasitics and test patterns of the macro
docs/       design notes, register map, integration guide for version 3, sign-off reports,
            figures
video/      explainer video of version 1.0
flow/runs/run1   complete run directory of version 1.0 (without the OpenROAD databases)
```

## Reproduce

Needs a container runtime with `ghcr.io/librelane/librelane:3.0.17` and the SKY130 PDK
(installed by LibreLane's `ciel`). `scripts/vm.sh` runs a command in that container through a
Lima VM on macOS; on Linux run the quoted commands in the container directly.

```
scripts/vm.sh 'sh scripts/sim_rtl.sh'                    # version 2 test bench
scripts/vm.sh 'sh scripts/sim_rtl3.sh'                   # version 3 test bench
python3 scripts/mutation_check.py                        # version 2 broken-RTL check
python3 scripts/mutation_check.py rtl3 tb/tb_eth_mac3.v  # version 3
flow/run.sh run2 config.json                             # version 2, RTL to GDS, about an hour
flow/run.sh run3 config3.json                            # version 3, about three hours
python3 scripts/summary.py flow/runs/run2                # sign-off numbers
python3 scripts/scan_vectors.py flow/runs/run2           # scan vectors (version 3: add "scan3")
scripts/vm.sh 'sh scripts/gl_sim.sh flow/runs/run2'      # routed netlist: test bench and scan test
scripts/collect.sh flow/runs/run2 v2                     # copy results to release/ and docs/reports/
python3 scripts/layout_blocks.py flow/runs/run2 blocks.html "Version 2"   # block-coloured layout
```

Version 1.1 and the pad ring: `v1/flow/run.sh` and `v1/flow/run_chip.sh`.

The checks on the routed netlist of version 3, after `flow/run.sh run3 config3.json`:

```
python3 scripts/scan_vectors.py flow/runs/run3 scan3     # chain test vectors
scripts/vm.sh 'python3 scripts/fault_sim.py flow/runs/run3 scan3'    # patterns and fault coverage, about 20 minutes
scripts/vm.sh 'TB=tb/tb_eth_mac3.v SCAN_TB=tb/tb_scan3.v PAT_TB=tb/tb_scan_pat3.v sh scripts/gl_sim.sh flow/runs/run3'
scripts/vm.sh 'sh scripts/sdf_sim.sh flow/runs/run3 max_ss_100C_1v60'    # delays of the layout, slow corner
scripts/vm.sh 'sh scripts/sdf_sim.sh flow/runs/run3 min_ff_n40C_1v95'    # fast corner
scripts/vm.sh 'python3 scripts/cdc_check.py flow/runs/run3'              # clock domain crossings
scripts/collect.sh flow/runs/run3 v3 && scripts/package_ip.sh flow/runs/run3 v3
```

Further arguments of `scripts/vm.sh` are paths to copy back from the container to the host
(`tb/vec`, `tb/out/scan3_faults.txt`, the logs), which `package_ip.sh` then picks up. The
layout of version 3 in this repository comes from one run of `flow/run.sh`;
[docs/reports/v3/flow.log](docs/reports/v3/flow.log) is its log.

Licence: Apache-2.0.

## Video

`video/` holds an explainer video of version 1.0, built with HyperFrames (HTML + GSAP rendered
by headless Chrome) and a Kokoro narration: `ethernet_mac_video.mp4` (4:17) and
`ethernet_mac_short.mp4` (1:25), with subtitles.
