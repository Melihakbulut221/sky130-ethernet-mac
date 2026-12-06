# sky130-ethernet-mac

A 10/100 Mbit/s Ethernet MAC with an MII interface, taken from Verilog to a routed, sign-off-clean
layout (GDS) on the open SkyWater 130 nm process (SKY130) with the open LibreLane flow.

**Not fabricated.** Every result here comes from simulation and layout tools; there is no silicon
measurement. This is the digital MAC only: the PHY (the analog line driver, receiver and clock
recovery) is a separate chip that connects to the MII pins.

![Layout](docs/img/layout_full.png)

| | |
|---|---|
| Die | 307 x 318 µm (0.098 mm²) |
| Standard cells | 4 889 (775 flip-flops), 57 % utilisation |
| Clocks | host 50 MHz, MII TX 25 MHz, MII RX 25 MHz, mutually asynchronous |
| Worst setup slack | +5.54 ns (slow corner, 20 ns host clock) |
| Worst hold slack | +0.06 ns |
| DRC (Magic and KLayout) | 0 errors |
| LVS (Netgen) | circuits match |
| Antenna violations | 0 |
| Power, typical corner | 5.2 mW (tool default switching activity) |
| Memory | 304 bits in flip-flops, no SRAM macro |

## Does Ethernet need SRAM?

The protocol does not; real products almost always have some. A frame can be processed in one pass
(the CRC is computed while the data streams by), so a MAC only needs enough storage to cross between
the PHY clocks and the host clock. This design uses two 16-entry flip-flop FIFOs and nothing else.
The price is that the host must take and supply bytes in real time, and a bad frame is only flagged
on its last byte. Store-and-forward MACs, and above all switches (packet buffers, address tables),
are where SRAM becomes unavoidable. A longer answer with numbers for 130 nm, in Turkish:
[docs/ethernet_ve_sram.md](docs/ethernet_ve_sram.md).

## What the chip does

```
 host (clk, 50 MHz)                                      PHY
 tx_data/valid/last/ready --> TX FIFO --> mac_tx --> MII TX (mii_tx_clk)
 rx_data/valid/last/err   <-- RX FIFO <-- mac_rx <-- MII RX (mii_rx_clk)
 cfg_addr/wdata/we/rdata  --> registers --> MDIO master --> MDC / MDIO
```

- **Transmit:** 7 bytes of preamble, start-of-frame delimiter, data, zero padding up to the 60-byte
  minimum, CRC-32 frame check sequence, then at least 96 bit times of inter-frame gap. If the host
  stops supplying bytes in mid frame the MAC raises TX_ER and discards the rest of that frame.
- **Receive:** preamble and delimiter detection, destination address filter (own address, broadcast,
  optional multicast, optional promiscuous), CRC check, FCS removal. Errors reported with the last
  byte: bad CRC, RX_ER from the PHY, odd nibble count, shorter than 64 bytes, longer than 1522
  bytes, FIFO overflow.
- **Management:** clause 22 MDIO master (read and write of PHY registers), MDC = clk / 32.
- **Registers:** MAC address, control bits, MDIO, two 8-bit frame counters. Map in
  [rtl/eth_mac_top.v](rtl/eth_mac_top.v).

Not included: half duplex (collisions, backoff), flow control (pause frames), VLAN handling beyond
the length limit, a frame buffer, pad ring, scan chain.

## Timing

Three unrelated clocks, constrained in [flow/eth.sdc](flow/eth.sdc). The MII numbers are the ones in
IEEE 802.3 clause 22: receive data valid 10 ns before and after RX_CLK, transmit data out 0 to 25 ns
after TX_CLK. Every crossing between clock domains goes through a Gray-pointer FIFO or a
synchroniser, so the three clocks are declared asynchronous to each other.

Worst slack at the nine sign-off corners (three process corners times three RC extractions):

![Worst slack per corner](docs/img/slack_corners.png)

Setup slack of every endpoint, by clock domain and corner:

![Setup slack](docs/img/slack_setup.png)

Hold slack of every endpoint:

![Hold slack](docs/img/slack_hold.png)

The tightest setup path is in the host domain: RX FIFO read pointer, through the read multiplexer,
to the `rx_data` pins, with 6 ns reserved for the host
([report](docs/reports/worst_setup_path_nom_ss.rpt)). The MII domains have about 10 ns or more to spare.

### Interface waveforms (from the simulation)

![TX start](docs/img/wave_tx_start.png)
![TX end](docs/img/wave_tx_end.png)
![RX start](docs/img/wave_rx_start.png)
![RX end](docs/img/wave_rx_end.png)
![MDIO read](docs/img/wave_mdio_read.png)

## Verification

One self-checking testbench ([tb/tb_eth_mac.v](tb/tb_eth_mac.v)) with stimulus from
[tb/gen_vectors.py](tb/gen_vectors.py). Expected frame check sequences come from Python's
`zlib.crc32`, so the hardware CRC is compared with an independent implementation. The three clocks
run at unrelated phases and the host applies random back-pressure.

- 14 transmitted frames checked nibble by nibble on the MII pins: 1 to 1514 bytes, padding, gap
  length, and one deliberate underrun.
- 23 received frames checked byte by byte: good frames from 64 to 1522 bytes, wrong address,
  broadcast, multicast, bad CRC, runt, RX_ER, odd nibble, short preamble, fragment, oversize, FIFO
  overflow and recovery, promiscuous mode. Frame counters checked at the end.
- MDIO read and write against a PHY model.
- The same test passes on the placed-and-routed gate-level netlist
  ([log](docs/reports/sim_gate_level.txt)).
- Eight deliberately broken versions of the RTL (wrong CRC polynomial, short gap, no padding and
  so on) all make the test fail ([log](docs/mutation_check.txt)).

## Layout and sign-off

LibreLane 3.0.17 (Yosys, OpenROAD, Magic, KLayout, Netgen), SKY130A, `sky130_fd_sc_hd` cells.
Results are in [release/](release/) (GDS, DEF, LEF, netlist, SDF, metrics) and
[docs/reports/](docs/reports/).

![Layout detail](docs/img/layout_zoom.png)

### What sits where

Every standard cell coloured by the block it belongs to (filler and tap cells not drawn). The block
of each cell is traced from the final netlist.

![Layout by block](docs/img/layout_blocks.png)

| Block | Where | Cells / flip-flops | What it does |
|---|---|---|---|
| TX FIFO | left | 705 / 184 | carries host bytes from the 50 MHz clock to the 25 MHz transmit clock |
| MAC transmit | lower right | 402 / 64 | preamble, start delimiter, padding, CRC-32, inter-frame gap |
| MAC receive | middle right | 552 / 113 | start delimiter search, address filter, CRC check, FCS strip |
| RX FIFO | bottom | 832 / 208 | carries received bytes from the receive clock to the host clock |
| MDIO master | top | 565 / 126 | management frames to the PHY registers, MDC divider |
| Host registers | top middle | 408 / 80 | MAC address, control bits, frame counters, read-back |
| Clock trees | spread | 215 / 0 | buffers for the three clocks |

Counts include the hold and drive buffers added during place and route. Transmit data runs left to
right (host pins, TX FIFO, MAC transmit, PHY pins); receive data runs from the right edge down
(PHY pins, MAC receive, RX FIFO, host pins).

## Known gaps

- **Slew at the slow corner:** 30 pins exceed the 0.75 ns transition limit at SS / 100 °C / 1.60 V
  with worst-case RC, by at most 0.06 ns
  ([report](docs/reports/checks_max_ss_100C_1v60.rpt)). Setup and hold are still met there. Two
  attempts to repair with a tighter target crashed OpenROAD's repair step, and a lower fan-out
  limit made it worse, so the first run was kept. One clock buffer drives 16 loads against a limit
  of 10.
- Gate-level simulation uses functional cell models with unit delays, not the SDF.
- Clock-domain crossings were reviewed by construction and exercised in simulation; no formal CDC
  tool was run. The MAC address is passed to the receive domain unsynchronised and must be written
  while reception is disabled.
- Power is the flow's estimate with default activity, not from simulated switching.
- No pads, no ESD, no scan: it is a core block, not a tape-out-ready chip.

## Reproduce

Needs a container runtime with `ghcr.io/librelane/librelane:3.0.17` and Python 3 with matplotlib
and klayout. `scripts/vm.sh` runs a command in that container through a Lima VM on macOS; on Linux
run the quoted commands in the container directly.

```
python3 tb/gen_vectors.py
scripts/vm.sh 'mkdir -p tb/out && iverilog -g2005 -o tb/out/sim tb/tb_eth_mac.v rtl/*.v && vvp -n tb/out/sim'
python3 scripts/mutation_check.py
flow/run.sh run1                                   # RTL to GDS, about 5 minutes
scripts/vm.sh 'sh scripts/gl_sim.sh flow/runs/run1'
scripts/vm.sh 'for c in tt_025C_1v80 ss_100C_1v60 ff_n40C_1v95; do RUN=flow/runs/run1 CORNER=$c OUT=flow/sta sta -exit flow/sta_endpoints.tcl; done' flow/sta
python3 scripts/plot_timing.py flow/runs/run1
python3 scripts/plot_waves.py                      # needs a simulation built with -DVCD
python3 scripts/render_layout.py release/eth_mac_top.gds <pdk>/sky130A/libs.tech/klayout/tech/sky130A.lyp
python3 scripts/layout_blocks_map.py && python3 scripts/layout_blocks_draw.py --labels   # block-coloured layout (HTML/SVG)
```

Licence: Apache-2.0.

## Video

`video/` holds an explainer video built with HyperFrames (HTML + GSAP rendered by headless Chrome) and a
Kokoro narration: `ethernet_mac_video.mp4` (4:17) and `ethernet_mac_short.mp4` (1:25), with subtitles.
`video/render.sh` rebuilds both; it expects the HyperFrames toolchain and the Kokoro model in sibling folders
(paths in `video/hf.sh` and `video/narr.py`). `flow/runs/run1` is the complete LibreLane run directory
(without the OpenROAD databases), `tb/out` the simulation build with the waveform dump.
