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
| Test | scan chains | scan chains | scan chains |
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
| Standard cells | 5 626 | 14 619 | 31 218 | 53 477 |
| Flip-flops | 775 | 775 | 2 345 | 3 621 |
| SRAM macros | 0 | 0 | 2 | 2 |
| Worst setup slack, typical (25 °C, 1.80 V) | +8.72 ns | +6.96 ns | +0.86 ns | +0.89 ns |
| Worst setup slack, slow (100 °C, 1.60 V) | +3.41 ns | +0.39 ns | +0.09 ns | +0.08 ns |
| Worst setup slack, fast (−40 °C, 1.95 V) | +9.55 ns | +9.43 ns | +1.15 ns | +1.18 ns |
| Worst hold slack, typical | +0.38 ns | +0.19 ns | +0.26 ns | +0.19 ns |
| Worst hold slack, slow | +0.19 ns | +0.022 ns | +0.31 ns | +0.11 ns |
| Worst hold slack, fast | +0.20 ns | +0.22 ns | +0.09 ns | +0.048 ns |
| Paths that miss setup (slow corners / others) | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Paths that miss hold (all corners) | 0 | 0 | 0 | 0 |
| DRC: Magic / KLayout | 0 / 0 | 16 / 0 | 0 / 0 | 0 / 0 |
| LVS differences | 0 | 0 | 0 | 0 |
| Antenna violations | 0 | 0 | 0 | 0 |
| Power, typical corner | 8 mW | 127 mW | 70 mW | 115 mW |
| Wire length | 0.13 m | 0.35 m | 0.81 m | 1.57 m |

Sign-off is static timing at nine corners (typical, slow and fast process, each with three
wire-parasitic extractions), Magic and KLayout DRC, Netgen LVS and the antenna check, all from
LibreLane 3.0.17. The full reports are in [docs/reports/](docs/reports), the layouts in
[release/](release).

![Worst slack per corner](docs/img/slack_versions.png)

**Version 3 closes at all nine corners, with little to spare.** The worst setup slack is
+0.08 ns at the slow corner with worst-case wires, and it is not a gigabit path: it is the
carry from the sub-nanosecond accumulator of the PTP clock into the seconds counter, in the
20 ns host clock domain. The tightest gigabit paths are the GMII receive pins (+0.11 ns), the
byte collection of the receiver (+0.22 ns) and the word buffer in front of the transmitter
(+0.35 ns); the release of the resets has 3.4 ns to spare. The worst hold slack is +0.05 ns,
at the GMII receive pins at the fast corner. No net fails the antenna check.

The layout that followed the bug fixes did not close: 60 paths missed the 8 ns cycle at the
slow corner, the worst by 0.58 ns. Two changes closed it.

- **Two register stages in the RTL.** Both failing groups were wire delay between the MAC
  blocks and the small FIFOs, which sit up to a millimetre apart on this die. The
  transmitter's decision to take the next word went to the FIFO and back within one cycle
  (2.5 mm of wire with ten buffers on it, 2.9 ns), and one gate of the receiver was left
  driving a 470 µm wire to the FIFO's write data on its own (2.1 ns). A two-word buffer now
  sits between the transmit FIFO and the transmitter, and the receiver puts the FIFO word
  together one cycle earlier in a register of its own
  ([docs/design.md](docs/design.md#version-3-the-modern-features)). The test bench passes
  with the same frame counts as before.
- **Six delay cells on the scan chain.** With the new RTL the routed layout met setup at all
  corners, but three links of the scan chain (the output of one flip-flop straight into the
  scan input of the next) missed hold at the fast corner, the worst by 0.05 ns. Their two
  flip-flops hang on different branches of the receive clock tree, and the skew between
  the branches after routing was larger than the hold repair had estimated. A flow step
  ([pad_scan_inputs.py](flow/librelane_plugin_eth/pad_scan_inputs.py)) puts a delay cell in
  front of the scan inputs listed in [flow/config3.json](flow/config3.json): these three and
  three more that had less than 0.1 ns. The flow was then run again from that step, on the
  saved state of the first pass. No functional path goes through these cells.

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

## Verification

Each version has one self-checking test bench with a PHY model, a host model with random
back-pressure, and a CRC routine of its own for the expected frame check sequences (checked
against the standard value CBF43926h for "123456789").

| | Version 2 ([tb/tb_eth_mac.v](tb/tb_eth_mac.v)) | Version 3 ([tb/tb_eth_mac3.v](tb/tb_eth_mac3.v)) |
|---|---|---|
| Test groups | MII transmit and receive, store and forward, address filter, flow control, both directions at once, half duplex, GMII | the same plus transmit queues, checksum offload, PTP, time-aware shaper, low power idle |
| Frames on the wire | 102 sent, 2 PAUSE, 22 collision fragments | 262 sent, 2 PAUSE, 22 collision fragments |
| Frames to the host | 100 | 154 |
| Smallest transmit gap seen | 96 bit times | 96 bit times |
| Broken-RTL check | 42 of 43 broken designs caught | 76 of 77 broken designs caught |
| Routed netlist, same test | PASS, same frame counts | PASS, same frame counts |
| Scan test on the routed netlist | PASS: 1387 + 289 + 649 flip-flops, 4030 bits checked | PASS: 2522 + 389 + 690 flip-flops, 6414 bits checked |

The broken-RTL check ([scripts/mutation_check.py](scripts/mutation_check.py)) builds one copy
of the design per deliberate bug (wrong CRC polynomial, short gap, hash bit looked up one byte
early, no backoff, wrong checksum position and so on) and counts how many make the test bench
fail. Logs: [version 2](docs/reports/v2/mutation_check.txt),
[version 3](docs/reports/v3/mutation_check.txt), [version 1.0](docs/mutation_check.txt).

The one broken design that neither test bench catches ignores a collision that is first seen
while the last two bytes of a frame leave the pins. The test benches force a collision in the
FCS, two bytes earlier, but not there, for a reason: in that case the MAC does count the frame
as lost, but its jam follows one byte time after the frame instead of directly, and the gap
check of the test bench would object. See below.

The first run of the check on version 3 missed three more, and two of them were gaps in the
test bench, now closed: nothing filled the receive buffer to exactly its last word, and no
test had a frame waiting in both transmit queues when both gates open. The third was not a
bug at all: writing a register in both phases of an APB transfer instead of only the second
writes the same value twice, so it is no longer on the list.

What the test benches do not do: pause times are checked only for 40 and 100 quanta, so the
borrow into the high byte of the pause timer never runs in simulation; the half-duplex checks
are one-sided (giving up early, or any late-collision threshold between 31 and 73 bytes, would
pass); the frame counts in the table are printed, not asserted; and 18 of the 42 broken
designs of version 2 (23 of the 76 of version 3) are caught by the watchdog (the simulation hangs)
rather than by a specific check.

## Bugs found by review

An independent review of the RTL after the first layouts of versions 2 and 3 found four
bugs. Three are fixed in the RTL and in the layouts of this repository. The first and the
third have tests that fail on the old RTL; the second has none.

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
  It has nine bits now, enough for a buffer full of the shortest frames. No test queues that
  many frames.
- **Fixed: counter read on APB (version 3).** The high byte of a 16-bit statistics counter
  was latched whenever the address lines pointed at a counter, whether or not this
  peripheral was selected, so a transfer to another peripheral between the two byte reads
  could spoil the high byte. The latch now needs the select.
- **Open: a collision in the last two bytes of a frame** (half duplex). The frame is counted
  as a late collision and dropped, which is right, but the 32-bit jam starts one byte time
  after the end of the frame instead of following it directly.

## What is not covered

- **No silicon.** And no formal clock-domain-crossing check: frame data and events cross
  through Gray-pointer FIFOs and two-flop synchronizers. Configuration (station and exact
  addresses, hash table, mode bits, the EEE timers) goes from the host domain straight into
  the MAC clock domains and is excluded from timing; it may only be written while the MAC is
  disabled.
- **Host timing assumptions.** Sign-off uses a clock uncertainty of 0.25 ns and a derate of
  5 %. The other chip is assumed to hold the host inputs for 1.0 ns after the clock edge;
  the slow-corner hold numbers of versions 2 and 3 depend on that (without it the host
  inputs would miss hold by 0.8 to 0.95 ns).
- **Gigabit margins are thin.** Version 2 meets 125 MHz at the slow corner with 0.09 ns to
  spare, and the GMII receive window with 0.09 ns on either side, under a clock uncertainty
  of 0.25 ns. Version 3 has 0.08 ns of setup slack at the slow corner and 0.05 ns of hold
  slack at the fast corner, and its GMII receive window is met with 0.11 ns (setup) and
  0.05 ns (hold). Before the two register stages went in, one layout of version 3 differed
  from the next by about half a nanosecond, so a placement of changed RTL can land on either
  side of zero again.
- **The scan-chain correction is a list.** The six scan inputs with a delay cell were taken
  from the sign-off report of one layout and are named by register in the configuration. A
  layout of changed RTL needs that list checked again.
- **SRAM timing model.** The macro comes with a typical-corner timing library only, and that
  one is used at all nine corners. Its slew limit of 0.04 ns, which no cell of this library
  can meet, is replaced by 1.5 ns ([flow/prepare_sram.py](flow/prepare_sram.py)); the SRAM
  pins see up to 1.4 ns at the slow corner. LVS treats the macros as black boxes. In Magic DRC the macros are abstract views; KLayout DRC
  runs on the full layout.
- **Slew targets.** At the slow corner with worst-case wires 156 pins on 34 nets of version 2
  are above the 0.75 ns transition target (worst 1.43 ns; the library tables end at 1.5 ns)
  and 41 nets are above the capacitance target. In version 3 it is 724 pins on 96 nets (worst
  1.27 ns) and 151 nets. The setup and hold numbers above include those slews.
- **Scan.** No test patterns were generated and no fault coverage was measured. The twenty
  flip-flops of the receive pin stage are not on a chain. In test mode the SRAM outputs are
  replaced by four scan flip-flops per memory, and the memory inputs are folded into
  flip-flops, so the memories themselves are not tested.
- **Gate-level simulation** uses functional cell models with a unit delay of 50 ps per cell,
  not the SDF.
- **Version 2 host side.** The 8-bit stream at 50 MHz moves at most 400 Mbit/s: single
  gigabit frames and short bursts, not a sustained gigabit stream. Version 3 removes that.
- **Not implemented:** RGMII, half duplex at 1000 Mbit/s, VLAN tag insertion or removal,
  IPv6 and IP-option checksums, more than two queues or four gate-list entries. Timestamps
  are taken on the host clock, so they carry up to 20 ns of jitter.
- **Limits of the version 3 features.** The time-aware shaper checks that a frame fits into
  its window when the frame is handed to the MAC, with a programmable guard time (reset value
  2 µs). The MAC may still be busy with the previous frame and its gap, held by a PAUSE, or
  waking from low power idle, so "nothing reaches into the next window" holds only if the
  guard time covers that; the test bench has no frame that fits by less than the guard. The
  PTP rate (addend) is written one byte at a time and takes effect at once, so a change that
  carries across bytes runs at a wrong rate for a few cycles. PTP over UDP is not recognised.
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
scripts/    simulation, mutation check, report and figure scripts
release/    GDS, DEF, LEF, netlist, SDF, metrics and scan chain order per version
docs/       design notes, register map, sign-off reports, figures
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
flow/run.sh run3 config3.json                            # version 3 (see the note below)
python3 scripts/summary.py flow/runs/run2                # sign-off numbers
python3 scripts/scan_vectors.py flow/runs/run2           # scan vectors (version 3: add "scan3")
scripts/vm.sh 'sh scripts/gl_sim.sh flow/runs/run2'      # routed netlist: test bench and scan test
scripts/collect.sh flow/runs/run2 v2                     # copy results to release/ and docs/reports/
python3 scripts/layout_blocks.py flow/runs/run2 blocks.html "Version 2"   # block-coloured layout
```

Version 3 gate-level simulation: `TB=tb/tb_eth_mac3.v SCAN_TB=tb/tb_scan3.v sh scripts/gl_sim.sh flow/runs/run3`.
Version 1.1 and the pad ring: `v1/flow/run.sh` and `v1/flow/run_chip.sh`.

The layout of version 3 in this repository was made in two passes: the flow from start to
finish with an empty `SCAN_HOLD_PADS`, then again from the step `Eth.PadScanInputs` on the
saved state of the step before it (`librelane --run-tag <tag> --from Eth.PadScanInputs -i
runs/<tag>/48-openroad-repairantennas/state_out.json config3.json`), with the list that is
now in `config3.json`. [docs/reports/v3/flow.log](docs/reports/v3/flow.log) is the log of
the first pass up to that step followed by the log of the second. A single run of
`flow/run.sh` with the list in place has not been done.

Licence: Apache-2.0.

## Video

`video/` holds an explainer video of version 1.0, built with HyperFrames (HTML + GSAP rendered
by headless Chrome) and a Kokoro narration: `ethernet_mac_video.mp4` (4:17) and
`ethernet_mac_short.mp4` (1:25), with subtitles.
