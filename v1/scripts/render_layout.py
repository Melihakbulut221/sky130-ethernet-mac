"""Render the final GDS with KLayout's Python module.

    python scripts/render_layout.py <gds> <sky130A.lyp>   -> docs/img/layout_full.png, layout_zoom.png
The layer properties file ships with the PDK (sky130A/libs.tech/klayout/tech/sky130A.lyp).
"""
import os
import sys
import klayout.db as db
import klayout.lay as lay

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
gds, lyp = sys.argv[1], sys.argv[2]
view = lay.LayoutView()
view.load_layout(gds, True)
view.load_layer_props(lyp)
view.max_hier()
view.set_config("background-color", "#000000")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")
view.zoom_fit()
view.save_image(os.path.join(ROOT, "docs", "img", "layout_full.png"), 2200, 2270)
box = view.box()
c = box.center()
view.zoom_box(db.DBox(c.x - 22, c.y - 14, c.x + 22, c.y + 14))
view.save_image(os.path.join(ROOT, "docs", "img", "layout_zoom.png"), 2200, 1400)
print("die box", box)
