# Integrating version 3 as a hard macro

Version 3 of the MAC is laid out as one block, 1900 µm × 900 µm, to be placed in a larger
SKY130 chip: a system-on-chip of its own, or the user area of a shuttle harness. This page is
what the integrator needs: the files, the pins, the constraints the block was closed against,
the rules its clock domain crossings rely on, the production test, and what is still open.

The block has no pads. The pad ring, the seal ring, metal fill and the chip-level checks belong
to the chip that contains it (see "What the chip still has to do").

## Files

Everything is in [release/v3](../release/v3).

| File | What it is |
|---|---|
| `eth_mac_top.gds.gz` | layout, with the two memory macros inside |
| `eth_mac_top.lef` | abstract for place and route: outline, pins, blockages |
| `eth_mac_top.def.gz` | placed and routed design |
| `eth_mac_top.nl.v` | gate-level netlist (no power pins) |
| `ip/eth_mac_top.spice.gz` | extracted netlist for LVS of the chip |
| `ip/lib/eth_mac_top__<corner>.lib` | timing model of the block, one per sign-off corner (nine) |
| `ip/sdf/eth_mac_top__<corner>.sdf.gz` | cell and wire delays for gate-level simulation: slow, typical, fast |
| `ip/spef/eth_mac_top.<min,nom,max>.spef.gz` | extracted wires, for timing analysis of the flat netlist |
| `ip/eth_mac_top.sdc` | the constraints of the sign-off run, as written by the timing tool |
| `ip/scan_patterns.txt.gz` | production test patterns with expected responses |
| `ip/scan_faults.txt` | fault coverage report of those patterns |
| `scan_chains.json` | order of the flip-flops in the three scan chains |

The nine corners are slow (ss, 100 °C, 1.60 V), typical (tt, 25 °C, 1.80 V) and fast (ff,
−40 °C, 1.95 V), each with minimum, nominal and maximum wire parasitics.

## Pins

Signal pins are on metal 2 (north and south edges) and metal 3 (west and east edges). The
order along each edge is in [flow/pin_order3.cfg](../flow/pin_order3.cfg): the stream input,
clock and reset on the west, the register bus and MDIO on the north, the stream output on the
south, the PHY on the east.

Power is `VPWR` (1.8 V) and `VGND`, on vertical metal 4 straps and horizontal metal 5 straps
that reach the edges of the block. The chip's power grid connects to the metal 5 straps. The
block uses all five metal layers, so nothing can be routed over it.

| Pins | Direction | Clock | Function |
|---|---|---|---|
| `clk` | in | | host clock, up to 50 MHz |
| `rst_n` | in | asynchronous | reset, active low |
| `s_axis_*` | in (`tready` out) | `clk` | frames to send, AXI4-Stream, 32 bits |
| `m_axis_*` | out (`tready` in) | `clk` | received frames, AXI4-Stream, 32 bits |
| `paddr psel penable pwrite pwdata prdata pready` | | `clk` | registers, APB, 8 bits ([registers.md](registers.md)) |
| `irq`, `pps` | out | `clk` | interrupt; pulse per second of the PTP clock |
| `mdc mdio_o mdio_oe mdio_i` | | `clk` | management interface of the PHY; `mdio_i` is synchronized |
| `clk125` | in | | 125 MHz reference for gigabit |
| `gmii_gtx_clk` | out | `clk125` | transmit clock to the PHY at gigabit speed |
| `gmii_tx_clk` | in | | transmit clock from the PHY at 10/100 Mbit/s (25 or 2.5 MHz) |
| `gmii_txd[7:0] gmii_tx_en gmii_tx_er` | out | transmit clock | |
| `gmii_rx_clk` | in | | receive clock from the PHY (125, 25 or 2.5 MHz) |
| `gmii_rxd[7:0] gmii_rx_dv gmii_rx_er` | in | `gmii_rx_clk` | |
| `gmii_col gmii_crs` | in | asynchronous | collision and carrier (half duplex); synchronized |
| `test_mode scan_en` | in | | production test; tie both low in the application |

## Timing the block was closed against

The constraints are in [flow/eth3.sdc](../flow/eth3.sdc). The numbers an integrator has to
match:

- **Clocks.** `clk` 20 ns, `clk125` 8 ns, `gmii_rx_clk` 8 ns, `gmii_tx_clk` 40 ns. The four are
  asynchronous to each other. Clock uncertainty 0.25 ns, clock transition 0.15 ns at the pin,
  5 % derate on every delay.
- **Host side** (`s_axis_*`, `m_axis_*`, the register bus, `irq`, `pps`, MDIO): inputs arrive
  between 1.0 ns and 6.0 ns after the rising edge of `clk` at the pin; outputs are valid 6.0 ns
  before the next edge. Inside a chip the 1.0 ns is the point to watch: logic that drives these
  inputs from the same clock tree needs that much delay, or the timing model of the block has
  to be used in the hold analysis of the chip, which then asks for it.
- **PHY side.** Receive: data valid from 2.0 ns before to 0 ns after the rising edge of
  `gmii_rx_clk` at the pins (IEEE 802.3, 35.5.2.3). Transmit at gigabit speed: data valid
  2.5 ns before and 0.5 ns after the rising edge of `gmii_gtx_clk` (35.5.2.2). These are the
  numbers of the standard at the pins of a chip; the pads and wires between this block and
  the chip's pins take their share out of them, so the pad delay on clock and data of each
  direction has to match.
- **Loads.** Outputs were timed into 33 fF, inputs as driven by a `sky130_fd_sc_hd__inv_2`
  (clock pins by a `clkbuf_16`).

The slack left at each corner is in [the sign-off summary](reports/v3/summary.md).

## Reset

`rst_n` is asynchronous and active low. It takes effect without a clock and is released
inside the block by one two-flip-flop synchronizer per clock domain, so each domain leaves
reset on its own clock. Hold it low for at least two periods of the slowest running clock. A
domain whose clock is not running stays in reset until its clock starts, which is what
happens to the receive side while the PHY has no link.

## Rules the clock domain crossings rely on

[scripts/cdc_check.py](../scripts/cdc_check.py) traces every flip-flop of the final netlist
back to the flip-flops in front of it and to its clock, and classifies each crossing
([report](reports/v3/cdc_check.txt)). There are three kinds, and nothing else:

1. **Two-flip-flop synchronizers** for single bits: FIFO pointers (Gray coded), toggles that
   hand over an event, the asynchronous inputs.
2. **FIFO memory** read in the other domain, with a pointer that was synchronized after the
   word was written.
3. **Configuration registers** of the host that the MAC logic reads directly: station and
   exact addresses, hash table, the mode bits of `CTRL0` and `CTRL1`, the EEE timers.

The third kind is safe only with this rule for the software: **change these registers while
the direction they control is switched off** (`CTRL0` bits 0 and 1), then switch it on. The
speed bit also selects the transmit clock: change it only with both directions off. A driver
that rewrites the address filter while receiving risks one wrongly filtered frame at that
moment, nothing more lasting.

## Production test

Three scan chains, one per clock domain, hold every flip-flop except 20 that sample the
receive pins on a clock path of their own.

| | chain 0 | chain 1 | chain 2 |
|---|---|---|---|
| clock pin | `clk` | `gmii_tx_clk` | `gmii_rx_clk` |
| scan input | `pwdata[0]` | `pwdata[1]` | `pwdata[2]` |
| scan output | `m_axis_tdata[0]` | `m_axis_tdata[1]` | `m_axis_tdata[2]` |
| flip-flops | 2555 | 389 | 690 |

With `test_mode` high the transmit domain runs on `gmii_tx_clk` whatever the speed bit says,
`rst_n` reaches every flip-flop directly, and the data outputs of the two memories are
replaced by scan flip-flops. `scan_en` high shifts the chains. `clk125` is held low.

The test has three parts:

1. **Chain test.** Reset, shift out (every flip-flop with a reset shows its reset value),
   then a flush pattern through each chain.
2. **Reset patterns.** Load the chains, pulse `rst_n` low, unload.
3. **Capture patterns.** Load the chains, apply the data inputs, compare the outputs, pulse
   the clock of one domain once with `scan_en` low, unload. Only one domain captures per
   pattern, so no result depends on the skew between two clock trees.

`ip/scan_patterns.txt.gz` holds parts 2 and 3: one pattern per line with the values to load,
the inputs, and what the outputs and the chains must show (the format is described at the top
of [scripts/fault_sim.py](../scripts/fault_sim.py)). Shifting is not timing critical; every
scan link has a delay cell, and the hold slack of the chains is in the sign-off summary.

**Coverage.** The chain test, 11 reset patterns and 4 754 capture patterns detect 98.28 % of
the 208 890 stuck-at faults of the routed netlist (stuck-at-0 and stuck-at-1 on every cell
pin). Of the 3 587 faults that are not detected, 1 837 have no pattern under the test
conditions: they sit behind `test_mode`, `scan_en`, tie cells, the memories or the 20
flip-flops outside the chains. Without them the coverage is 99.15 %. For the other 1 750 the
pattern search was given up. [ip/scan_faults.txt](../release/v3/ip/scan_faults.txt) lists
both groups by register. The coverage was measured by the fault simulator of this
repository ([scripts/fault_sim.py](../scripts/fault_sim.py)), not by a commercial tool.

**The memories are not tested by scan.** Their address, data and control inputs are observed
by scan flip-flops and their outputs are replaced in test mode, so the logic around them is
covered, but the cells themselves are not. There is no built-in memory test. A chip that
needs one has to add it around the block or test the memories through the frame path: every
word of both memories is written and read back by filling the buffers with frames of known
content while the host holds `m_axis_tready` low.

## What was checked, and with what

| Check | Tool | Result |
|---|---|---|
| Timing, nine corners | OpenSTA on extracted wires | no path misses setup or hold; worst setup slack +0.14 ns (slow), worst hold slack +0.05 ns (fast), both at the GMII receive pins |
| Design rules | Magic and KLayout decks of the PDK | 0 violations |
| Layout against netlist | netgen | match |
| Antenna | OpenROAD | 0 violations |
| Function, RTL | Icarus Verilog, self-checking test bench | pass |
| Function, routed netlist | same test bench, unit delays | pass |
| Function, routed netlist with the delays of the layout | same test bench, short run at gigabit speed, slow and fast corner | pass at both; clock-to-pin delays within 0.01 ns of the timing report ([slow](reports/v3/sim_sdf_max_ss_100C_1v60.txt), [fast](reports/v3/sim_sdf_min_ff_n40C_1v95.txt)) |
| Test bench strength | 87 copies of the RTL with one deliberate bug each ([log](reports/v3/mutation_check.txt)) | the test bench fails on all 87 |
| Scan test | chain test, pattern sample and forced faults on the routed netlist | pass |
| Clock domain crossings | structural check on the routed netlist | pass |

## What is still open

- **No silicon.** Nothing here has been fabricated or measured.
- **The memory timing at the slow and fast corners is an estimate.** The PDK ships the
  memory macro with a timing model for the typical corner only. The slow and fast models used
  here are the typical one scaled by the ratios of the standard cells between the corners
  ([flow/prepare_sram.py](../flow/prepare_sram.py)). The memories sit in the 50 MHz domain,
  where the scaled numbers still leave nanoseconds of slack, but a characterization of the
  macro (circuit simulation of the extracted layout at each corner) is what a tape-out needs.
- **No memory test** (above).
- **No transition-delay test.** The scan patterns target stuck-at faults. A delay defect on a
  125 MHz path is only caught by an at-speed functional test.
- **Power grid.** The flow's static estimate of the voltage drop inside the block is 3 mV on
  `VPWR` and 4 mV on `VGND`, for the average power of the typical corner and an ideal supply
  at the block's own straps. The drop of the chip's grid on the way to the block comes on
  top. There is no dynamic analysis, no electromigration check, and no analysis of noise
  between wires (crosstalk) beyond the derate.
- **Simulation with annotated delays does not check setup and hold** of the cells (the
  simulator does not evaluate them); the timing analysis does. It covers the gigabit traffic
  and the bus tests, not the whole test bench, and the memories run with the delays of
  their simulation model.

## What the chip still has to do

The block is one part of a chip. Around it the chip needs pads with ESD protection and their
own timing on the PHY side, a power grid connected to the metal 5 straps of the block, clock
sources for the four clocks, the seal ring and the metal fill of the foundry flow, and the
chip-level sign-off: design rules and LVS of the assembled layout, antenna check of the wires
that connect to the block's pins, and timing analysis with the block's timing models.
[v1/flow/chip.json](../v1/flow/chip.json) shows version 1.1 of the MAC taken through a pad ring this way.
