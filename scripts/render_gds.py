"""Render a GDS with KLayout's Python module (pya): inside the LibreLane container, or on any
machine with the klayout package from PyPI.

  python3 scripts/render_gds.py <gds> <output prefix> [zoom x y w h]

Writes <prefix>_full.png (whole die, 3600 pixels wide) and, with a zoom box in micrometres,
<prefix>_zoom.png. The layer colours are the PDK's (sky130A.lyp, found in the container's PDK
or given in the environment variable SKY130_LYP).
"""
import glob
import os
import sys

import pya

gds, prefix = sys.argv[1], sys.argv[2]
lyp = os.environ.get("SKY130_LYP") or sorted(
    glob.glob("/pdk/ciel/sky130/versions/*/sky130A/libs.tech/klayout/tech/sky130A.lyp"))[-1]
lv = pya.LayoutView()
lv.set_config("grid-visible", "false")
lv.set_config("grid-show-ruler", "false")
lv.set_config("text-visible", "false")
lv.set_config("background-color", "#000000")
lv.load_layout(gds)
lv.max_hier()
lv.load_layer_props(lyp)
box = lv.active_cellview().layout().top_cell().dbbox()
width = 3600
lv.zoom_box(box)
lv.save_image_with_options(prefix + "_full.png", width, int(width * box.height() / box.width()), oversampling=2)
print("die", box)
if len(sys.argv) > 6:
    x, y, w, h = (float(v) for v in sys.argv[3:7])
    lv.zoom_box(pya.DBox(x, y, x + w, y + h))
    lv.save_image_with_options(prefix + "_zoom.png", 2400, int(2400 * h / w), oversampling=2)
