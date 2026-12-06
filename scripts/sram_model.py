"""Make the PDK's SRAM simulation model usable with Icarus Verilog.

  python3 scripts/sram_model.py <pdk model .v> <output .v>

The OpenRAM model uses its memory array in $display calls before declaring it, which Icarus
rejects. This moves the declaration up and switches the per-access messages off; nothing
else is changed.
"""
import re
import sys

src = open(sys.argv[1]).read()
decl = re.search(r"^reg \[DATA_WIDTH-1:0\]\s+mem \[0:RAM_DEPTH-1\];\n", src, re.M)
assert decl, "memory declaration not found"
src = src[:decl.start()] + src[decl.end():]
anchor = re.search(r"^\s*reg\s+csb0_reg;\n", src, re.M)
assert anchor, "anchor not found"
src = src[:anchor.start()] + "  " + decl.group(0) + src[anchor.start():]
src, n = re.subn(r"parameter VERBOSE = 1", "parameter VERBOSE = 0", src)
assert n == 1
open(sys.argv[2], "w").write(src)
