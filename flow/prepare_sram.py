"""Copy the SRAM timing library out of the PDK with a usable slew limit, and derive slow- and
fast-corner versions of it.

  python3 flow/prepare_sram.py      (inside the container, from the project root)

The OpenRAM .lib files carry max_transition 0.04 ns on their pins, which no sky130 cell can
meet (the resizer aborts with RSZ-0090). The copies in flow/sramlib/ use 1.5 ns instead.

The PDK ships this macro for the typical corner only (TT, 1.8 V, 25 C). Two more files are
written here for the configurations that ask for them (version 3):

  ..._SS_1p6V_100C.lib   every delay, transition, setup time, pulse width and period of the
                         typical file times SLOW; hold times unchanged
  ..._FF_1p95V_n40C.lib  the same quantities, and the hold times, times FAST

SLOW and FAST are the ratios of the standard-cell delays between the corners of
sky130_fd_sc_hd (median over the tables of buffers, gates, multiplexers and flip-flops:
rise 2.45 / fall 2.65 slow against typical, 0.76 / 0.68 fast against typical; the less
favourable of each pair is used). This is an estimate that keeps the memory paths from being
analysed with typical numbers at the slow and fast corners. It is not a characterization of
the memory: that needs circuit simulation of the extracted macro at each corner.
"""
import glob
import os
import re

M = "sky130_sram_2kbyte_1rw1r_32x512_8"
SLOW, FAST = 2.65, 0.68
DELAY_GROUPS = ("cell_rise", "cell_fall", "rise_transition", "fall_transition")
CONSTRAINT_GROUPS = ("rise_constraint", "fall_constraint")
NUM = re.compile(r"-?\d+\.\d+(?:[eE][-+]?\d+)?")


def derate(text, factor, hold_factor, tag, volt, temp):
    """Scales the timing numbers of a .lib; power and capacitance are left alone."""
    out = []
    group = ttype = None
    in_values = False
    for line in text.splitlines(keepends=True):
        m = re.match(r"\s*(\w+)\s*\(.*\)\s*\{", line)
        if m:
            group = m.group(1)
            if group == "timing":
                ttype = None
        m = re.search(r'timing_type\s*:\s*"?(\w+)"?', line)
        if m:
            ttype = m.group(1)
        if "values(" in line:
            in_values = True
        if in_values:
            k = None
            if group in DELAY_GROUPS:
                k = factor
            elif group in CONSTRAINT_GROUPS:
                k = hold_factor if ttype == "hold_rising" else factor
            if k is not None and k != 1.0:
                head, sep, tail = line.partition("values(") if "values(" in line else ("", "", line)
                tail = NUM.sub(lambda n: "%.4f" % (float(n.group(0)) * k), tail)
                line = head + sep + tail
            if ");" in line:
                in_values = False
        out.append(line)
    text = "".join(out)
    text = text.replace("_TT_1p8V_25C_lib", "_%s_lib" % tag)
    text = re.sub(r"(\bvoltage\s*:\s*)1\.8", r"\g<1>%s" % volt, text)
    text = re.sub(r"(nom_voltage\s*:\s*)1\.8", r"\g<1>%s" % volt, text)
    text = re.sub(r"(voltage_map\s*\(\s*VCCD1\s*,\s*)1\.8", r"\g<1>%s" % volt, text)
    text = re.sub(r"(\btemperature\s*:\s*)25", r"\g<1>%s" % temp, text)
    text = re.sub(r"(nom_temperature\s*:\s*)25", r"\g<1>%s" % temp, text)
    return text


src = glob.glob("/pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/lib/%s_TT_1p8V_25C.lib" % M)[0]
os.makedirs("flow/sramlib", exist_ok=True)
text, n = re.subn(r"max_transition\s*:\s*0\.04", "max_transition : 1.5", open(src).read())
open("flow/sramlib/%s_TT_1p8V_25C.lib" % M, "w").write(text)
open("flow/sramlib/%s_SS_1p6V_100C.lib" % M, "w").write(derate(text, SLOW, 1.0, "SS_1p6V_100C", "1.6", "100"))
open("flow/sramlib/%s_FF_1p95V_n40C.lib" % M, "w").write(derate(text, FAST, FAST, "FF_1p95V_n40C", "1.95", "-40"))
print("%s: %d max_transition entries changed" % (M, n))
