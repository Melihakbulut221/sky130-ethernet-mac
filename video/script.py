"""Narration of the SKY130 Ethernet MAC video. Numbers come from ../docs/timing_summary.json.

(scene key, section label, narration). FULL is the long cut, SHORT the short one (same scene code, fewer words).
"""
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = json.load(open(os.path.join(ROOT, "docs", "timing_summary.json")))
D = S["design"]
SETUP = min(S["signoff_worst_slack_ns"]["setup"].values())
HOLD = min(S["signoff_worst_slack_ns"]["hold"].values())
CELLS, FLOPS = D["stdcells"], D["cell_classes"]["sequential_cell"]
DIE = D["die_um"]
WIRE_MM = D["wirelength_um"] / 1000
SLEW = D["max_slew_violations"]
HB = round(D["hold_buffers"], -2)
assert D["magic_drc"] == 0 and D["klayout_drc"] == 0 and D["lvs_errors"] == 0 and D["antenna_nets"] == 0
assert D["setup_violations"] == 0 and D["hold_violations"] == 0

FULL = [
    ("title", "Intro",
     "This is an Ethernet chip, designed from scratch on an open 130 nm process. "
     "A 10 and 100 megabit Ethernet MAC, taken from Verilog all the way to a routed layout, with open tools only. "
     "And it starts with a question. Does Ethernet need SRAM?"),
    ("sram", "The question",
     "The protocol does not. A frame can be handled in a single pass: the checksum is computed while the bytes stream by, "
     "and only compared at the end. So nothing has to be stored. "
     "What a MAC really needs is a small buffer, to cross from the clock of the line to the clock of the host. "
     "Here that is two FIFOs of 16 entries, built from flip-flops. 304 bits in total, and no SRAM macro. "
     "Real products add memory for comfort: a few kilobytes, so that a slow processor does not lose frames. "
     "And a switch cannot live without it. Its packet queues and address tables are mostly SRAM."),
    ("blocks", "The design",
     "Here is the chip. On the left, the host: a simple byte stream in each direction, running at 50 MHz. "
     "On the right, the PHY, the analog chip that drives the cable. It talks MII: four data bits at 25 MHz. "
     "And it supplies two clocks of its own, one for transmit and one for receive. "
     "In between sit the transmitter, the receiver, the two FIFOs, and a small management port, MDIO, "
     "that reads and writes the registers of the PHY."),
    ("tx", "The design",
     "Transmitting a frame. The host pushes bytes into the FIFO. "
     "The MAC sends seven bytes of preamble, a start marker, and then the data, low nibble first. "
     "Short frames are padded to 60 bytes. Then come the four bytes of the CRC, "
     "and at least 96 bit times of silence before the next frame. "
     "The preamble does a second job here: it gives the small FIFO time to fill."),
    ("rx", "The design",
     "Receiving is the mirror image, with one trick. The last four bytes of a frame are the checksum. "
     "But the receiver cannot know which bytes are the last ones, until the line goes quiet. "
     "So every byte waits in a delay line, five bytes long. "
     "When the frame ends, the checksum is dropped, and the last data byte goes to the host with a verdict: good or bad. "
     "Bad means a wrong CRC, an error from the PHY, a frame that is too short or too long, or a FIFO that overflowed."),
    ("cdc", "The design",
     "Three clocks, and none of them is related to the others. "
     "Every signal that crosses goes through a FIFO with Gray coded pointers, where only one bit changes at a time, "
     "or through a two flop synchronizer. The timing tool is then told to treat the three clocks as asynchronous."),
    ("verify", "Verification",
     "Verification. One self checking testbench sends 14 frames out and 23 frames in. "
     "Good ones, wrong addresses, bad checksums, runts, oversize frames, an overflow. "
     "The expected checksums come from Python, so the hardware CRC is compared with an independent one. "
     "Then I broke the design on purpose, 8 times. A wrong polynomial, a short gap, no padding. All 8 were caught. "
     "And the same test passes on the final gate level netlist."),
    ("flow", "Layout",
     "Now the layout. LibreLane takes the Verilog through synthesis, placement, clock trees, routing and sign-off. "
     f"The result: {CELLS} standard cells, {FLOPS} of them flip-flops, on a die of {DIE[0]:.0f} by {DIE[1]:.0f} microns. "
     f"That is a tenth of a square millimeter, with {WIRE_MM:.0f} millimeters of wire."),
    ("timing", "Timing",
     "Does it meet timing? The slowest path is in the host domain: out of the receive FIFO, through its read multiplexer, to the output pins. "
     f"At the slow corner, hot and at low voltage, it still has {SETUP:.1f} ns to spare, out of 20. "
     f"Hold is the tight one, and the tool added about {HB} delay buffers to keep it positive. All nine corners pass."),
    ("signoff", "Sign-off",
     "Sign-off. Zero design rule errors, in two checkers. Layout and schematic match. No antenna violations. "
     f"And the gaps. {SLEW} pins exceed the slew limit at the slowest corner, by 0.06 ns at most. "
     "This is the digital MAC only: no analog PHY, no pads. "
     "And it was not fabricated. Every number here comes from simulation and layout tools."),
    ("outro", "Result",
     "So, does Ethernet need SRAM? For a MAC like this one, no. 304 flip-flops are enough. "
     "The Verilog, the testbench, the layout and every timing report are on GitHub."),
]

SHORT = [
    ("title", "Intro",
     "An Ethernet chip on an open 130 nm process, from Verilog to a routed layout, with open tools only. "
     "And one question. Does Ethernet need SRAM?"),
    ("sram", "The question",
     "The protocol does not. A frame is handled in a single pass, so nothing has to be stored. "
     "A MAC only needs two small FIFOs to cross between clocks. Here: 304 bits in flip-flops, and no SRAM macro. "
     "Switches are another story. Their queues and tables are mostly SRAM."),
    ("blocks", "The design",
     "The host sends and receives a byte stream. The MAC adds the preamble, the padding and the CRC, "
     "checks incoming frames, and talks MII to the PHY."),
    ("verify", "Verification",
     "One testbench checks 14 frames out and 23 frames in, against checksums from Python. "
     "I broke the design 8 times on purpose. All 8 were caught."),
    ("flow", "Layout",
     f"The layout: {CELLS} standard cells on a die of {DIE[0]:.0f} by {DIE[1]:.0f} microns. A tenth of a square millimeter."),
    ("timing", "Timing",
     f"Timing is met at all nine corners, with {SETUP:.1f} ns to spare at the slow one."),
    ("signoff", "Sign-off",
     "Zero design rule errors. Layout and schematic match. "
     f"The gaps: {SLEW} small slew violations at the slowest corner, no PHY, no pads, and not fabricated."),
    ("outro", "Result",
     "So for a MAC like this one, no SRAM needed. Everything is on GitHub."),
]
