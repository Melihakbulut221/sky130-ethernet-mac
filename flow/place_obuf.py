"""Write the placement of the SRAM output cells into the flow configurations.

  python3 flow/place_obuf.py

Each cell (sram_obuf in rtl/eth_util.v) goes just above the dout1 pin it takes: the pins
are on the top edge of the macro. The x positions are the pin centres from the macro LEF
(sky130_sram_2kbyte_1rw1r_32x512_8.lef, PIN dout1[n]); the macro origins are read from the
configuration, so this has to be run again when a macro moves.
"""
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
PIN_X = [143.67, 155.23, 167.47, 181.07, 192.63, 205.55, 217.79, 230.71, 242.95, 255.87, 268.11,
         281.03, 292.59, 304.83, 318.43, 330.67, 342.91, 355.15, 368.07, 379.63, 393.23, 405.47,
         417.71, 429.95, 442.19, 455.11, 468.03, 480.27, 492.51, 505.43, 516.99, 530.59]
MACRO_H = 416.54
BUF = {"u_sram_tx": "u_tq_buf", "u_sram_rx": "u_rq_buf"}

for name in ("config.json", "config3.json"):
    path = os.path.join(HERE, name)
    cfg = json.load(open(path))
    halo = cfg.get("FP_MACRO_VERTICAL_HALO", 10)
    inst = cfg["MACROS"]["sky130_sram_2kbyte_1rw1r_32x512_8"]["instances"]
    place = {}
    for macro, buf in BUF.items():
        x0, y0 = inst[macro]["location"]
        assert inst[macro]["orientation"] == "N"
        for n, px in enumerate(PIN_X):
            place["%s.u_b%d" % (buf, n)] = {
                "location": [round(x0 + px - 1.0, 2), round(y0 + MACRO_H + halo + 2.0, 2)],
                "orientation": "N",
            }
    cfg["MANUAL_GLOBAL_PLACEMENTS"] = place
    json.dump(cfg, open(path, "w"), indent=4)
    print(name, len(place), "cells placed")
