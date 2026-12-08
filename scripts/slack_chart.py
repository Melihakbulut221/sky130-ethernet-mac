"""Worst setup and hold slack per sign-off corner, one row per design, as one SVG page.

  python3 scripts/slack_chart.py <out.html> "<label>=<summary.md>" ...

The summary files are the ones scripts/collect.sh writes (docs/reports/<name>/summary.md).
Turn the page into a PNG with scripts/html_png.sh.
"""
import html
import math
import re
import sys

out = sys.argv[1]
designs = []
for arg in sys.argv[2:]:
    label, path = arg.split("=", 1)
    rows = []
    for line in open(path):
        m = re.match(r"\| (\w+_(tt|ss|ff)_\w+) \| ([-\d.]+) \| ([-\d.]+) \|", line)
        if m:
            rows.append((m.group(1), m.group(2), float(m.group(3)), float(m.group(4))))
    designs.append((label, rows))

# validated default palette (light surface): blue, orange, aqua, in fixed order
COL = {"tt": "#257de0", "ss": "#f47230", "ff": "#00b894"}
NAME = {"tt": "typical, 25 °C, 1.80 V", "ss": "slow, 100 °C, 1.60 V", "ff": "fast, −40 °C, 1.95 V"}
INK, INK2, GRID, AXIS = "#191919", "#666666", "#e7e7e7", "#c2c2c2"
W, ROW, TOP = 1600, 74, 150
LEFT = 330
PANEL_W = 560
GAP = 70
H = TOP + ROW * len(designs) + 90


def scale(lo, hi, x0):
    return lambda v: x0 + (v - lo) / (hi - lo) * PANEL_W


def ticks(lo, hi, step):
    v = lo
    while v <= hi + 1e-9:
        yield round(v, 3)
        v += step


o = ['<!doctype html><html><head><meta charset="utf-8"><style>html,body{margin:0;background:#ffffff}'
     'text{font-family:-apple-system,"Helvetica Neue",Helvetica,Arial,sans-serif}</style></head><body>'
     '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % (W, H, W, H)]
o.append('<text x="40" y="48" font-size="28" font-weight="700" fill="%s">Worst timing slack at the nine sign-off corners</text>' % INK)
o.append('<text x="40" y="78" font-size="17" fill="%s">Each dot is one corner (three process corners × three wire-parasitic '
         'extractions). Right of the zero line the timing is met.</text>' % INK2)
lx = 40
for k in ("tt", "ss", "ff"):
    o.append('<circle cx="%d" cy="104" r="7" fill="%s"/><text x="%d" y="110" font-size="16" fill="%s">%s</text>'
             % (lx + 7, COL[k], lx + 22, INK2, NAME[k]))
    lx += 60 + len(NAME[k]) * 8.6
panels = [("Setup slack (ns)", 2, -2.0, 10.0, 2.0), ("Hold slack (ns)", 3, -0.2, 0.5, 0.1)]
for p, (title, col, lo, hi, step) in enumerate(panels):
    x0 = LEFT + p * (PANEL_W + GAP)
    data = [q[col] for _, rows in designs for q in rows]
    lo = min(lo, math.floor(min(data) / step) * step)
    hi = max(hi, math.ceil(max(data) / step) * step)
    sx = scale(lo, hi, x0)
    y0, y1 = TOP - 8, TOP + ROW * len(designs)
    o.append('<text x="%d" y="%d" font-size="17" font-weight="600" fill="%s">%s</text>' % (x0, TOP - 20, INK, title))
    for t in ticks(lo, hi, step):
        x = sx(t)
        zero = abs(t) < 1e-9
        o.append('<line x1="%.1f" y1="%d" x2="%.1f" y2="%d" stroke="%s" stroke-width="%s"/>'
                 % (x, y0, x, y1, AXIS if zero else GRID, 2 if zero else 1))
        o.append('<text x="%.1f" y="%d" font-size="14" fill="%s" text-anchor="middle">%s</text>'
                 % (x, y1 + 22, INK2, ("%g" % t)))
    for r, (label, rows) in enumerate(designs):
        y = TOP + ROW * r + ROW / 2
        if p == 0:
            name, _, sub = label.partition("|")
            o.append('<text x="40" y="%.0f" font-size="18" font-weight="600" fill="%s">%s</text>' % (y - 2, INK, html.escape(name)))
            o.append('<text x="40" y="%.0f" font-size="14" fill="%s">%s</text>' % (y + 18, INK2, html.escape(sub)))
        o.append('<line x1="%d" y1="%.0f" x2="%d" y2="%.0f" stroke="%s"/>' % (x0, y, x0 + PANEL_W, y, GRID))
        vals = sorted(rows, key=lambda q: q[col])
        for i, q in enumerate(sorted(rows, key=lambda q: "tsf".index(q[1][0]))):
            jitter = (i % 3 - 1) * 9
            v = min(max(q[col], lo), hi)
            o.append('<circle cx="%.1f" cy="%.1f" r="6.5" fill="%s" stroke="#ffffff" stroke-width="2">'
                     '<title>%s: %s %.3f ns</title></circle>' % (sx(v), y + jitter, COL[q[1]], q[0], title, q[col]))
        worst = vals[0][col]
        # the summaries hold three decimals: below 0.1 ns show them all instead of rounding twice
        o.append('<text x="%.1f" y="%.1f" font-size="14" fill="%s" text-anchor="end">%s</text>'
                 % (sx(max(worst, lo)) - 14, y + 5, INK, ("%+.3f" if abs(worst) < 0.1 else "%+.2f") % worst))
o.append('<text x="40" y="%d" font-size="14" fill="%s">The number is the worst corner of the row. Setup of the 10/100 designs is '
         'measured against a 20 ns host clock and 40 ns MII clocks, that of the gigabit designs also against the 8 ns '
         'GMII clocks.</text>' % (H - 22, INK2))
o.append("</svg></body></html>")
open(out, "w").write("\n".join(o))
print("canvas %d x %d" % (W, H))
