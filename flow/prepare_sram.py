"""Copy the SRAM timing library out of the PDK with a usable slew limit.

  python3 flow/prepare_sram.py      (inside the container, from the project root)

The OpenRAM .lib files carry max_transition 0.04 ns on their pins, which no sky130 cell can
meet (the resizer aborts with RSZ-0090). The copy in flow/sramlib/ uses 1.5 ns instead;
nothing else is changed. The PDK ships this macro for the typical corner only, so the same
file is used at every corner: SRAM paths are not derated at the slow and fast corners.
"""
import glob
import os
import re

M = "sky130_sram_2kbyte_1rw1r_32x512_8"
src = glob.glob("/pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/lib/%s_TT_1p8V_25C.lib" % M)[0]
os.makedirs("flow/sramlib", exist_ok=True)
text, n = re.subn(r"max_transition\s*:\s*0\.04", "max_transition : 1.5", open(src).read())
open("flow/sramlib/%s_TT_1p8V_25C.lib" % M, "w").write(text)
print("%s: %d max_transition entries changed" % (M, n))
