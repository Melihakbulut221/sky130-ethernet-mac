Does Ethernet need SRAM? I designed an Ethernet chip on an open 130 nm process to find out. 🔌🧩

A 10/100 Mbit/s Ethernet MAC with an MII interface, taken from Verilog to a routed, sign-off-clean layout on SkyWater SKY130 with open tools only (Yosys, OpenROAD, Magic, KLayout, Netgen via LibreLane).

🧠 The answer
• The protocol does not need it: a frame is processed in one pass, the CRC is computed while the bytes stream by
• A MAC only has to cross from the PHY clocks to the host clock: two 16-entry FIFOs, 304 bits, all flip-flops, no SRAM macro
• Real products add a few kilobytes so a slow processor does not drop frames; in a switch, packet queues and address tables are mostly SRAM

🏗️ What is on the chip
• Transmit: preamble, start delimiter, padding to 60 bytes, CRC-32, 96-bit inter-frame gap, underrun handling
• Receive: address filter, CRC check, FCS stripped through a 5-byte delay line, errors flagged on the last byte
• MDIO master for the PHY registers
• Three unrelated clocks (50 MHz host, 25 MHz MII TX and RX), crossed with Gray-pointer FIFOs and synchronizers

🧪 Verification
• One self-checking testbench: 14 frames out, 23 frames in, expected checksums from Python's zlib
• 8 deliberately broken versions of the RTL, all 8 caught
• The same test passes on the placed-and-routed gate-level netlist

📐 Layout
• 4,889 standard cells (775 flip-flops) on a 307 × 318 µm die, 0.098 mm²

Results and caveats
✅ Timing met at all nine sign-off corners: worst setup slack +5.54 ns of a 20 ns clock, worst hold +0.06 ns
✅ DRC 0 errors (Magic and KLayout), LVS match, no antenna violations
⚠️ 30 pins exceed the slew limit at the slowest corner, by at most 0.06 ns
⚠️ Digital MAC only: no analog PHY, no pad ring, full duplex only
⚠️ Not fabricated: every number comes from simulation and layout tools

Lesson: the memory in an Ethernet chip is there for the system around it, not for the protocol. Take away the slow host and the switching, and 304 flip-flops are enough.

Verilog, testbench, GDS and every timing report: https://github.com/Melihakbulut221/sky130-ethernet-mac

#ASIC #ChipDesign #Ethernet #SKY130 #OpenSourceSilicon #Verilog
