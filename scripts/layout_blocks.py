"""Draw the layout of a finished run with every standard cell coloured by the block it belongs to.

  python3 scripts/layout_blocks.py flow/runs/<tag> <out.html> "<title>"

Reads final/nl/*.nl.v and final/def/*.def. Cells whose output net (or instance name) keeps a
hierarchical name are seeds; the others take the label of the cells they drive, then of the
cells that drive them. Cell widths come from the gap to the next cell in the row (the rows
are full of filler cells, so no LEF is needed). Writes one HTML page with an SVG; turn it into
a PNG with a headless browser:

  chrome-headless-shell --screenshot=out.png --window-size=1920,<height printed> out.html
"""
import collections
import glob
import html
import re
import sys

run, out_path, title = sys.argv[1], sys.argv[2], sys.argv[3]

# block key, name, colour, regular expression on net / instance names, description
BLOCKS = [
    ("rxio", "Receive pin stage", "#f2c14e", r"^u_rx_io\.|^io_rx",
     "Samples RXD, RX_DV, RX_ER behind a delay line of clock-buffer cells; second stage on the falling edge."),
    ("rx", "MAC receive", "#d28e05", r"^u_rx\.|^u_rs_rx|^u_s_\w*rx|^rx_clk$",
     "Start delimiter, bytes from nibbles, address filter (exact, hash), CRC-32 check, PAUSE detection."),
    ("tx", "MAC transmit", "#00a888", r"^u_tx\.|^u_rs_tx|^u_txclk|^u_s_\w*tx|^crs_tx|^col_tx",
     "Preamble, padding, CRC-32, inter-frame gap, PAUSE frames, collisions and backoff, low power idle."),
    # u_tx_stage: the two-word buffer between the transmit FIFO and mac_tx (version 3)
    ("cdc", "Clock-crossing FIFOs", "#e24d8b", r"^u_(tx|rx|pq|vd)_fifo\.|^u_tx_stage\.|^tf_|^ts_(rdata|re|empty)|^rf_|^pq_|^vd_",
     "Gray-pointer FIFOs that carry 32-bit words between the host clock and the two MAC clocks."),
    ("csum", "Checksum offload", "#e2e8f0", r"^u_(txp|rxp)\.u_parse\.",
     "Follows each frame in 32-bit words: IPv4 header sum, TCP/UDP sum with pseudo header."),
    ("txp", "Transmit buffer control", "#338ced", r"^u_txp\.|^t_s[01]_|^t_byp|^t_obs|^u_tq_buf|^t_mem",
     "Writes host frames into the TX SRAM, commits complete frames, rewinds for a retransmission."),
    ("rxp", "Receive buffer control", "#e76624", r"^u_rxp\.|^r_s[01]_|^r_byp|^r_obs|^u_rq_buf|^r_mem",
     "Writes received frames into the RX SRAM, drops bad ones, hands good ones to the host."),
    ("ptp", "IEEE 1588 clock", "#5eead4", r"^u_ptp\.|^ptp_|^rx_ptp|^tx_ptp|^ts_tgl",
     "Seconds / nanoseconds counter with a fine rate adjustment, receive and transmit timestamps, PPS."),
    ("qbv", "Time-aware scheduler", "#fb7185", r"^u_qbv\.|^qbv_",
     "802.1Qbv gate list on the PTP clock; decides which of the two transmit queues may start a frame."),
    ("mdio", "MDIO master", "#a3e635", r"^u_mdio\.|^md_",
     "Management frames to the PHY registers, MDC divider."),
    ("regs", "Registers and counters", "#9887ef",
     r"^u_regs\.|^ex_addr|^hash|^mac_addr|^ex_en|^cfg_|^u_rs_sys|^regs_|^lpi_|^c_\w+$|^p(addr|wdata|rdata)|^u_s_",
     "Control bits, station and filter addresses, hash table, statistics counters, interrupt."),
    ("clk", "Clock trees", "#8a8f98", r"^$",
     "Buffers that deliver the four clocks to the flip-flops."),
]
KEYS = [b[0] for b in BLOCKS]
INFO = {b[0]: b for b in BLOCKS}
MACRO_SIZE = {"sky130_sram_2kbyte_1rw1r_32x512_8": (683.1, 416.54)}
MACRO_NAME = {"u_sram_tx": "TX frame buffer", "u_sram_rx": "RX frame buffer"}


def group(name):
    n = name.lstrip("\\").strip()
    for key, _, _, rx, _ in BLOCKS:
        if key != "clk" and re.search(rx, n):
            return key
    return None


nl = open(glob.glob(run + "/final/nl/*.nl.v")[0]).read()
cells = {}
for m in re.finditer(r"^ (sky130_fd_sc_hd__\w+) (\S+)\s+\((.*?)\);", nl, re.S | re.M):
    pins = dict((p, n.strip()) for p, n in re.findall(r"\.(\w+)\(([^)]*)\)", m.group(3)))
    cells[m.group(2).lstrip("\\")] = (m.group(1), pins)
OUT = {"X", "Y", "Q", "Q_N", "COUT", "SUM", "HI", "LO"}
PWR = ("VPWR", "VGND", "VPB", "VNB")
drv = {}
load = collections.defaultdict(list)
for c, (t, p) in cells.items():
    for pin, net in p.items():
        if pin in OUT:
            drv[net] = c
        elif pin not in PWR:
            load[net].append(c)
lab = {}
for c, (t, p) in cells.items():
    if re.match(r"clkbuf|clkload|delaybuf", c):
        lab[c] = "clk"
        continue
    g = group(c)
    if g is None:
        for pin, net in p.items():
            if pin in OUT:
                g = group(net) or g
    if g:
        lab[c] = g
skip = {n for n, l in load.items() if len(l) > 40}
for it in range(80):
    new = {}
    for c, (t, p) in cells.items():
        if c in lab:
            continue
        f = collections.Counter()
        b = collections.Counter()
        for pin, net in p.items():
            if pin in PWR or net in skip:
                continue
            if pin in OUT:
                for l in load[net]:
                    if lab.get(l) not in (None, "clk"):
                        f[lab[l]] += 1
            else:
                d = drv.get(net)
                if d and lab.get(d) not in (None, "clk"):
                    b[lab[d]] += 1
                g = group(net)
                if g:
                    b[g] += 1
        if f:
            new[c] = f.most_common(1)[0][0]
        elif b and it > 2:
            new[c] = b.most_common(1)[0][0]
    if not new:
        break
    lab.update(new)

d = open(glob.glob(run + "/final/def/*.def")[0]).read()
die = re.search(r"DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)", d)
W, H = int(die.group(3)) / 1000, int(die.group(4)) / 1000
comp = d[d.index("\nCOMPONENTS"):d.index("END COMPONENTS")]
rows = collections.defaultdict(list)
macros = []
for m in re.finditer(r"- (\S+) (\S+) .*?(?:PLACED|FIXED) \( (-?\d+) (-?\d+) \)", comp):
    name, typ, x, y = m.group(1).replace("\\", ""), m.group(2), int(m.group(3)), int(m.group(4))
    if typ in MACRO_SIZE:
        macros.append((name, x / 1000, y / 1000) + MACRO_SIZE[typ])
    else:
        rows[y].append((x, name, typ))
rects = collections.defaultdict(list)
cnt = collections.Counter()
ff = collections.Counter()
cen = collections.defaultdict(lambda: [0.0, 0.0, 0.0])
other = 0
for y, r in rows.items():
    r.sort()
    for i, (x, n, t) in enumerate(r):
        w = (r[i + 1][0] - x) if i + 1 < len(r) else 1380
        if re.match(r"FILLER|TAP|PHY|ANTENNA|decap", n) or "fill" in t or "decap" in t or "tapvpwr" in t or "diode" in t:
            continue
        g = lab.get(n)
        if g is None:
            other += 1
            continue
        cnt[g] += 1
        if re.search(r"__s?df", t):
            ff[g] += 1
        a = w * 2.72
        c = cen[g]
        c[0] += (x + w / 2) / 1000 * a
        c[1] += (y / 1000 + 1.36) * a
        c[2] += a
        rects[g].append((x / 1000, y / 1000, w / 1000))
pins = re.findall(r"- (\S+) \+ NET \S+ \+ DIRECTION (\w+).*?PLACED \( (-?\d+) (-?\d+) \)",
                  d[d.index("\nPINS"):d.index("END PINS")], re.S)

CW = 1920
S = (CW - 2 * 60) / W
OX, OY = 60, 150
ch = H * S
LEG_Y = OY + ch + 84
used = [k for k in KEYS if cnt[k]]
COLS = 4
LEG_ROWS = -(-len(used) // COLS)
CH = int(LEG_Y + LEG_ROWS * 112 + 44)


def px(x):
    return OX + x * S


def py(y):
    return OY + (H - y) * S


o = ["""<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;background:#0d1117} svg{display:block}
text{font-family:-apple-system,"Helvetica Neue",Helvetica,Arial,sans-serif;fill:#e6edf3}
.t{font-size:40px;font-weight:700} .s{font-size:21px;fill:#9aa4b2}
.pin{font-size:18px;fill:#c9d1d9;font-weight:600}
.ln{font-size:22px;font-weight:700} .ld{font-size:16.5px;fill:#b6bfca} .lc{font-size:16px;fill:#8b949e}
.lab{font-size:23px;font-weight:700;paint-order:stroke;stroke:#0d1117;stroke-width:7px;stroke-linejoin:round}
.mac{font-size:30px;font-weight:700;fill:#c9d1d9} .mac2{font-size:19px;fill:#8b949e}
</style></head><body><svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">""" % (CW, CH, CW, CH)]
o.append('<text x="60" y="62" class="t">%s</text>' % html.escape(title))
o.append('<text x="60" y="98" class="s">Placed and routed on SKY130, %.2f × %.2f mm. Every small rectangle is one standard cell, '
         'coloured by the block it belongs to; filler, tap and diode cells are not drawn.</text>' % (W / 1000, H / 1000))
o.append('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" fill="#161b22" stroke="#3d444d" stroke-width="2"/>'
         % (OX - 4, OY - 4, W * S + 8, ch + 8))
for name, x, y, w, h in macros:
    o.append('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" fill="#1f2630" stroke="#58606b" stroke-width="2"/>'
             % (px(x), py(y + h), w * S, h * S))
    cx, cy = px(x + w / 2), py(y + h / 2)
    o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="mac">%s</text>' % (cx, cy - 6, MACRO_NAME.get(name, name)))
    o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="mac2">SRAM macro, 512 × 32 bit (2 KB)</text>' % (cx, cy + 24))
for g in used:
    o.append('<g fill="%s">' % INFO[g][2])
    for x, y, w in rects[g]:
        o.append('<rect x="%.1f" y="%.1f" width="%.2f" height="%.2f"/>' % (px(x), py(y + 2.72), max(w * S - 0.15, 0.3), 2.72 * S - 0.25))
    o.append("</g>")
for n, dr, x, y in pins:
    o.append('<circle cx="%.1f" cy="%.1f" r="2.2" fill="#e6edf3"/>' % (px(int(x) / 1000), py(int(y) / 1000)))


def pin_class(n):
    n = n.replace("\\", "")
    if re.match(r"gmii_rx|gmii_col|gmii_crs", n):
        return "PHY receive (GMII / MII)"
    if re.match(r"gmii_tx|gmii_gtx|clk125", n):
        return "PHY transmit (GMII / MII)"
    if re.match(r"md", n):
        return "MDIO"
    if re.match(r"tx_|s_axis", n):
        return "host: frames to send"
    if re.match(r"rx_|m_axis", n):
        return "host: received frames"
    if re.match(r"cfg_|p(addr|wdata|rdata|sel|enable|write|ready)|irq", n):
        return "host: registers"
    if re.match(r"scan|test", n):
        return "scan test"
    if re.match(r"pps|ptp", n):
        return "PPS"
    return None


side = collections.defaultdict(collections.Counter)
for n, dr, x, y in pins:
    x, y = int(x) / 1000, int(y) / 1000
    s = "L" if x < 5 else "R" if x > W - 5 else "B" if y < 5 else "T"
    c = pin_class(n)
    if c:
        side[s][c] += 1


def side_text(s):
    return " · ".join(k for k, v in side[s].most_common(3))


o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="pin">%s</text>' % (OX + W * S / 2, OY - 14, html.escape(side_text("T"))))
o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="pin">%s</text>' % (OX + W * S / 2, OY + ch + 28, html.escape(side_text("B"))))
o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="pin" transform="rotate(-90 %.0f %.0f)">%s</text>'
         % (OX - 18, OY + ch / 2, OX - 18, OY + ch / 2, html.escape(side_text("L"))))
o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="pin" transform="rotate(90 %.0f %.0f)">%s</text>'
         % (OX + W * S + 22, OY + ch / 2, OX + W * S + 22, OY + ch / 2, html.escape(side_text("R"))))
# block names: at the densest spot of each block (a block can be U-shaped around a macro, so
# its centre of gravity may lie somewhere else), kept inside the die and apart from each other
BIN = 40.0
placed = []
for g in sorted(used, key=lambda k: -cnt[k]):
    if g == "clk" or cnt[g] < 60:
        continue
    hist = collections.Counter()
    for x, y, w in rects[g]:
        hist[(int((x + w / 2) // BIN), int(y // BIN))] += w
    smooth = {}
    for (i, j) in hist:
        smooth[(i, j)] = sum(hist.get((i + a, j + b), 0) for a in (-1, 0, 1) for b in (-1, 0, 1))
    tw = len(INFO[g][1]) * 12.8
    for (i, j), _ in sorted(smooth.items(), key=lambda kv: -kv[1]):
        near = [(x + w / 2, y + 1.36, w) for x, y, w in rects[g]
                if abs(x + w / 2 - (i + 0.5) * BIN) < 1.5 * BIN and abs(y - (j + 0.5) * BIN) < 1.5 * BIN]
        a = sum(n[2] for n in near)
        lx = px(sum(n[0] * n[2] for n in near) / a)
        ly = py(sum(n[1] * n[2] for n in near) / a) + 8
        lx = min(max(lx, OX + tw / 2 + 6), OX + W * S - tw / 2 - 6)
        box = (lx - tw / 2, ly - 24, lx + tw / 2, ly + 8)
        if all(box[2] < b[0] or box[0] > b[2] or box[3] < b[1] or box[1] > b[3] for b in placed):
            placed.append(box)
            o.append('<text x="%.0f" y="%.0f" text-anchor="middle" class="lab">%s</text>' % (lx, ly, INFO[g][1]))
            break


def wrap(s, n):
    lines, cur = [], ""
    for w in s.split():
        if len(cur) + len(w) + 1 > n:
            lines.append(cur)
            cur = w
        else:
            cur = (cur + " " + w).strip()
    lines.append(cur)
    return lines


colw = (CW - 120) / COLS
for i, g in enumerate(used):
    lx = 60 + (i % COLS) * colw
    ly = LEG_Y + (i // COLS) * 112
    o.append('<rect x="%.0f" y="%.0f" width="20" height="20" rx="4" fill="%s"/>' % (lx, ly - 17, INFO[g][2]))
    o.append('<text x="%.0f" y="%.0f" class="ln">%s</text>' % (lx + 30, ly, INFO[g][1]))
    extra = "{:,} cells".format(cnt[g]) + (" · {:,} flip-flops".format(ff[g]) if ff[g] else "")
    o.append('<text x="%.0f" y="%.0f" class="lc">%s</text>' % (lx + 30, ly + 22, extra))
    yy = ly + 43
    for line in wrap(INFO[g][4], 52):
        o.append('<text x="%.0f" y="%.0f" class="ld">%s</text>' % (lx + 30, yy, html.escape(line)))
        yy += 20
o.append('<text x="60" y="%d" class="lc">Cell counts include the buffers added during place and route. '
         'The block of each cell is traced from the final netlist. Not fabricated.</text>' % (CH - 18))
o.append("</svg></body></html>")
open(out_path, "w").write("\n".join(o))
print("canvas %d x %d; cells %s; not labelled %d" % (CW, CH, dict((k, (cnt[k], ff[k])) for k in used), other))
