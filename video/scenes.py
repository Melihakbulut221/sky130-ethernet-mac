"""Scenes of the SKY130 Ethernet MAC video (HyperFrames). Numbers come from ../docs/timing_summary.json,
pictures from ../docs/img (copied to film/assets by build.py)."""
import json
import os

from kit import (AMBER, BLUE, CYAN, DIMC, GREEN, INK, LINE, MONO, MUTED, ORANGE, PANEL, PANEL2, PINK, RED, VIOLET, YELLOW,
                 G, P, R, Scene, Tx, esc, polyd, tri, ROOT)

S = json.load(open(os.path.join(ROOT, "docs", "timing_summary.json")))
D = S["design"]
WS = S["signoff_worst_slack_ns"]
REPO = "github.com/Melihakbulut221/sky130-ethernet-mac"


def at(tm, key, phrase, frac, shift=0.0):
    return tm.at(key, phrase, shift=shift, frac=frac)


def chip(sc, name, x, y, text, color=INK, size=24, border=LINE, bg=PANEL2):
    sc.div(name, x, y, text, size=size, color=color, weight=700, cls="pill", style=f"border-color:{border};background:{bg};")


def note(sc, name, x, y, text, t, col=AMBER, w=560, size=27):
    sc.div(name, x, y, text, size=size, color=INK, weight=600, w=w,
           style=f"padding:16px 22px;border-left:6px solid {col};background:{PANEL2}ee;border-radius:10px;line-height:1.3;")
    sc.fin(name, t, x=-20, d=0.5)


def stat(sc, name, x, y, val, unit, label, t, col=AMBER, w=300, size=64, dec=0, count=True, pre=""):
    sc.div(name + "v", x, y, f"{pre}{val:.{dec}f}" if not count else "0", size=size, color=col, weight=800, font=MONO, style="letter-spacing:-0.03em;")
    sc.div(name + "u", x, y + size * 1.08, unit, size=24, color=col, weight=700)
    sc.div(name + "l", x, y + size * 1.08 + 32, label, size=21, color=MUTED, weight=500, w=w)
    sc.fin([name + "v", name + "u", name + "l"], t, y=18, d=0.5)
    if count:
        sc.count(name + "v", 0, val, t, 1.1, dec=dec, pre=pre, sep=False)


def picture(sc, name, src, x, y, w, h=None, white=False):
    bg = "background:#fff;padding:6px;" if white else ""
    sc.img(name, src, x, y, w, h, style=f"border-radius:10px;box-shadow:0 0 0 2px {LINE},0 24px 50px #0009;{bg}")


def strip(sc, x, y, h, segs, prefix="f"):
    """A frame drawn as a row of labelled segments: (label, sub, width, colour). Returns the x of every segment."""
    xs = []
    for k, (lab, sub, w, col) in enumerate(segs):
        inner = R(x, y, w - 8, h, stroke=col, fill=PANEL2, rx=10, sw=3)
        inner += Tx(x + (w - 8) / 2, y + h / 2 + 9, lab, size=26, fill=col, w=800, anchor="middle")
        if sub:
            inner += Tx(x + (w - 8) / 2, y + h + 34, sub, size=20, fill=MUTED, w=500, anchor="middle")
        sc.svg(G(sc.n(f"{prefix}{k}"), inner))
        xs.append(x)
        x += w
    return xs


# ============================================================================ cover
def s_cover(tm, t0, t1):
    sc = Scene("c0", t0, t1, enter="none")
    sc.div("k", 0, 60, "ETHERNET MAC · SKY130", size=84, color=INK, weight=900, w=1920, align="center", style="letter-spacing:.04em;")
    sc.div("k2", 0, 170, "10/100 Mbit/s · MII · open 130 nm process · open tools", size=34, color=MUTED, weight=700, w=1920, align="center")
    picture(sc, "lay", "layout_full.png", 690, 260, 540)
    sc.div("re", 0, 850, "FROM VERILOG TO LAYOUT", size=80, color=AMBER, weight=900, w=1920, align="center", style="letter-spacing:.12em;line-height:1;")
    sc.div("f", 0, 950, "Simulation and layout results · not fabricated", size=24, color=MUTED, weight=500, w=1920, align="center")
    sc.to("stage", t0 + 0.02, d=t1 - t0, e="none", scale=1.02, transformOrigin="50% 50%")
    return sc


def s_title(tm, t0, t1):
    sc = Scene("s1", t0, t1)
    t = tm.s("title", 0)
    sc.title("An Ethernet chip on an open 130 nm process", t)
    picture(sc, "lay", "layout_full.png", 100, 250, 640)
    sc.fin("lay", t + 0.3, y=30, d=0.8)
    sc.to("lay", t + 1.2, d=t1 - t - 1.6, e="none", scale=1.05, transformOrigin="50% 50%")
    cards = [("SKY130", "SkyWater 130 nm, open PDK", ORANGE, "130 nm", 0.15), ("10 / 100 Mbit/s", "Ethernet MAC with MII", AMBER, "megabit", 0.35),
             ("Verilog → GDS", "synthesis, place, route, sign-off", CYAN, "Verilog", 0.5), ("open tools only", "Yosys · OpenROAD · Magic · KLayout · Netgen", GREEN, "open tools", 0.65)]
    for k, (a, b, c, cue, fr) in enumerate(cards):
        y = 250 + 132 * k
        sc.div(f"c{k}a", 860, y, a, size=50, color=c, weight=800, font=MONO, style="letter-spacing:-0.03em;")
        sc.div(f"c{k}b", 860, y + 62, b, size=25, color=MUTED, weight=500)
        sc.fin([f"c{k}a", f"c{k}b"], at(tm, "title", cue, fr), x=30, d=0.5)
    tq = at(tm, "title", "Does Ethernet", 0.85)
    sc.div("q", 860, 800, "Does Ethernet need SRAM?", size=64, color=INK, weight=900,
           style=f"padding:14px 30px;border:3px solid {AMBER};border-radius:16px;background:{PANEL2};")
    sc.pop("q", tq, s=0.8)
    return sc


def s_sram(tm, t0, t1):
    sc = Scene("s2", t0, t1)
    t = tm.s("sram", 0)
    sc.title("Does Ethernet need SRAM?", t, sub="The protocol: no. Real products: usually. Switches: always.")
    segs = [("preamble", "7 bytes", 250, MUTED), ("SFD", "1", 90, MUTED), ("destination · source · type", "14 bytes", 430, CYAN),
            ("data", "46 to 1500 bytes", 640, CYAN), ("FCS (CRC-32)", "4 bytes", 300, AMBER)]
    strip(sc, 90, 290, 70, segs)
    tf = at(tm, "sram", "single pass", 0.08)
    for k in range(len(segs)):
        sc.fin(f"f{k}", tf - 0.5 + 0.12 * k, y=16, d=0.4)
    # the CRC runs over the frame while it streams by
    sc.svg(f'<rect id="{sc.n("sweep")}" x="430" y="284" width="1070" height="82" rx="12" fill="{AMBER}" fill-opacity="0.16"/>')
    ts = at(tm, "sram", "checksum is computed", 0.12)
    sc.ft("sweep", ts, 2.6, {"scaleX": 0, "svgOrigin": "430 325", "opacity": 1}, {"scaleX": 1}, e="none")
    sc.to("sweep", ts + 3.2, d=0.4, opacity=0)
    sc.div("cmp", 1500, 400, "compare once, at the end", size=22, color=AMBER, weight=700)
    sc.fin("cmp", at(tm, "sram", "only compared", 0.18), y=10, d=0.4)

    tb = at(tm, "sram", "small buffer", 0.3)
    note(sc, "n1", 90, 470, "A MAC only has to cross from the line clock to the host clock", tb, col=CYAN, w=640)
    t3 = at(tm, "sram", "304 bits", 0.45)
    stat(sc, "bits", 90, 610, 304, "bits of storage", "two 16-entry FIFOs, in flip-flops", t3, col=AMBER, w=360, size=96)
    chip(sc, "zero", 470, 640, "0 SRAM macros", color=GREEN, size=30, border=GREEN)
    sc.pop("zero", at(tm, "sram", "no SRAM macro", 0.5), s=0.7)

    # how much memory, on a log scale
    rows = [("this MAC", "304 bit, flip-flops", 110, AMBER, "304 bits", 0.45),
            ("MAC that buffers a frame", "a few kilobytes of SRAM", 430, BLUE, "Real products", 0.65),
            ("switch", "megabits of SRAM", 640, RED, "a switch", 0.82)]
    sc.div("bh", 900, 470, "MEMORY NEEDED (log scale)", size=20, color=MUTED, weight=700, style="letter-spacing:.14em;")
    sc.fin("bh", t3, y=10, d=0.4)
    for k, (a, b, w, c, cue, fr) in enumerate(rows):
        y = 530 + 130 * k
        tt = at(tm, "sram", cue, fr)
        sc.div(f"r{k}b", 900, y + 34, "", style=f"width:{w}px;height:34px;border-radius:8px;background:{c};")
        sc.div(f"r{k}a", 900, y - 6, a, size=27, color=INK, weight=700)
        sc.div(f"r{k}c", 900 + w + 18, y + 36, b, size=23, color=c, weight=600)
        sc.fin([f"r{k}a", f"r{k}c"], tt, x=20, d=0.4)
        sc.ft(f"r{k}b", tt, 0.8, {"scaleX": 0, "transformOrigin": "0% 50%", "opacity": 1}, {"scaleX": 1})
        sc.set(f"r{k}b", t0, opacity=0)
    return sc


def s_blocks(tm, t0, t1):
    sc = Scene("s3", t0, t1)
    t = tm.s("blocks", 0)
    sc.title("Inside the chip", t, sub="eth_mac_top: three clock domains, two FIFOs")
    sc.svg(R(430, 262, 700, 650, stroke=DIMC, fill="none", rx=22, sw=2.5, id=sc.n("die"), extra='stroke-dasharray="10 10"'))
    sc.svg(Tx(450, 296, "eth_mac_top", size=22, fill=MUTED, w=700, font=MONO, id=sc.n("dien")))
    sc.card("host", 80, 420, 250, 300, "Host", "byte stream · 50 MHz", col=BLUE, ts=40, ss=20)
    sc.card("phy", 1300, 420, 250, 300, "PHY", "analog · separate chip", col=ORANGE, ts=40, ss=20)
    sc.card("txf", 470, 330, 230, 120, "TX FIFO", "16 x 9 bit", col=AMBER, ts=28)
    sc.card("tx", 840, 330, 250, 120, "mac_tx", "preamble · pad · CRC", col=AMBER, ts=28)
    sc.card("rxf", 470, 560, 230, 120, "RX FIFO", "16 x 10 bit", col=CYAN, ts=28)
    sc.card("rx", 840, 560, 250, 120, "mac_rx", "filter · CRC check", col=CYAN, ts=28)
    sc.card("reg", 470, 770, 230, 100, "registers", None, col=VIOLET, ts=26)
    sc.card("md", 840, 770, 250, 100, "MDIO master", None, col=VIOLET, ts=26)
    sc.wire("w1", [(330, 480), (400, 480), (400, 390), (470, 390)], AMBER, head=(470, 390, 0))
    sc.wire("w2", [(700, 390), (840, 390)], AMBER, head=(840, 390, 0))
    sc.wire("w3", [(1090, 390), (1210, 390), (1210, 480), (1300, 480)], AMBER, head=(1300, 480, 0))
    sc.wire("w4", [(1300, 620), (1090, 620)], CYAN, head=(1090, 620, 180))
    sc.wire("w5", [(840, 620), (700, 620)], CYAN, head=(700, 620, 180))
    sc.wire("w6", [(470, 620), (400, 620), (400, 660), (330, 660)], CYAN, head=(330, 660, 180))
    sc.wire("w7", [(205, 720), (205, 820), (470, 820)], VIOLET, head=(470, 820, 0))
    sc.wire("w8", [(700, 820), (840, 820)], VIOLET, head=(840, 820, 0))
    sc.wire("w9", [(1090, 820), (1425, 820), (1425, 720)], VIOLET, head=(1425, 720, -90))
    sc.wire("cab", [(1550, 570), (1840, 570)], ORANGE, sw=8, dash="3 26")
    sc.svg(Tx(1695, 540, "cable", size=24, fill=ORANGE, w=700, anchor="middle", id=sc.n("cabt")))
    th = at(tm, "blocks", "On the left", 0.04)
    tp = at(tm, "blocks", "On the right", 0.12)
    tm_ = at(tm, "blocks", "It talks MII", 0.25)
    tc = at(tm, "blocks", "two clocks", 0.3)
    ti = at(tm, "blocks", "In between", 0.36)
    tmd = at(tm, "blocks", "management port", 0.6)
    sc.pop("host", th)
    sc.pop("phy", tp)
    sc.link("cab", tp + 0.4, head=False, speed=50)
    sc.fin("cabt", tp + 0.5, y=10, d=0.4)
    sc.fin(["die", "dien"], ti - 0.3, y=0, d=0.5)
    for k, nme in enumerate(("txf", "tx", "rxf", "rx")):
        sc.pop(nme, ti + 0.15 * k)
    for k, w in enumerate(("w1", "w2", "w3")):
        sc.link(w, ti + 0.7 + 0.2 * k, d=0.5)
    for k, w in enumerate(("w4", "w5", "w6")):
        sc.link(w, ti + 1.3 + 0.2 * k, d=0.5)
    sc.pop("reg", tmd)
    sc.pop("md", tmd + 0.15)
    for k, w in enumerate(("w7", "w8", "w9")):
        sc.link(w, tmd + 0.4 + 0.2 * k, d=0.5, speed=40)
    chip(sc, "mii", 1165, 300, "MII · 4 bit · 25 MHz", color=ORANGE, size=22, border=ORANGE)
    sc.fin("mii", tm_, y=12, d=0.4)
    chip(sc, "ck0", 80, 330, "clk · 50 MHz", color=BLUE, size=22, border=BLUE)
    sc.fin("ck0", th + 0.5, y=12, d=0.4)
    chip(sc, "ck1", 1580, 420, "mii_tx_clk", color=AMBER, size=22, border=AMBER)
    chip(sc, "ck2", 1580, 660, "mii_rx_clk", color=CYAN, size=22, border=CYAN)
    sc.fin("ck1", tc, x=20, d=0.4)
    sc.fin("ck2", tc + 0.5, x=20, d=0.4)
    return sc


def s_tx(tm, t0, t1):
    sc = Scene("s4", t0, t1)
    t = tm.s("tx", 0)
    sc.title("Transmit: building the frame", t)
    segs = [("preamble", "7 x 0x55", 260, MUTED), ("SFD", "0xD5", 110, MUTED), ("data", "low nibble first", 520, CYAN),
            ("padding", "zeros, up to 60 bytes", 300, VIOLET), ("FCS", "CRC-32, 4 bytes", 250, AMBER), ("gap", "96 bit times", 300, DIMC)]
    strip(sc, 90, 240, 70, segs)
    cues = [("seven bytes", 0.2), ("start marker", 0.3), ("then the data", 0.38), ("padded", 0.5), ("four bytes", 0.6), ("96 bit", 0.7)]
    for k, (cue, fr) in enumerate(cues):
        sc.pop(f"f{k}", at(tm, "tx", cue, fr), so=f"{90 + sum(s[2] for s in segs[:k]) + segs[k][2] / 2:.0f} 275")
    picture(sc, "wv", "wave_tx_start.png", 470, 392, 980, white=True)
    sc.fin("wv", at(tm, "tx", "pushes bytes", 0.1), y=30, d=0.7)
    note(sc, "n", 90, 560, "The preamble takes 640 ns: time for the 16-entry FIFO to fill", at(tm, "tx", "second job", 0.85), col=AMBER, w=340, size=25)
    sc.div("cap2", 1480, 560, "from the simulation:<br/>host stream (blue)<br/>MII pins (orange)", size=23, color=MUTED, weight=500, style="line-height:1.4;")
    sc.fin("cap2", at(tm, "tx", "pushes bytes", 0.1) + 0.5, x=20, d=0.5)
    return sc


def s_rx(tm, t0, t1):
    sc = Scene("s5", t0, t1)
    t = tm.s("rx", 0)
    sc.title("Receive: where does the frame end?", t, sub="The checksum looks like data until RX_DV falls")
    x0, y0, w, h = 520, 330, 150, 130
    labs = ["FCS", "FCS", "FCS", "FCS", "data"]
    sc.wire("in", [(180, y0 + h / 2), (x0 - 20, y0 + h / 2)], CYAN, head=(x0 - 20, y0 + h / 2, 0))
    sc.svg(Tx(180, y0 + h / 2 - 26, "bytes from MII", size=24, fill=CYAN, w=700, id=sc.n("inl")))
    for k in range(5):
        x = x0 + k * (w + 14)
        col = AMBER if k < 4 else GREEN
        sc.svg(G(sc.n(f"b{k}"), R(x, y0, w, h, stroke=LINE, fill=PANEL2, rx=14, sw=3, id=sc.n(f"b{k}r")) +
                 Tx(x + w / 2, y0 + h / 2 + 12, labs[k], size=34, fill=col, w=800, anchor="middle", id=sc.n(f"b{k}t"))))
        sc.org[f"b{k}"] = f"{x + w / 2:.0f} {y0 + h / 2:.0f}"
    xe = x0 + 5 * (w + 14)
    sc.wire("out", [(xe, y0 + h / 2), (xe + 330, y0 + h / 2)], GREEN, head=(xe + 330, y0 + h / 2, 0))
    sc.svg(Tx(xe + 350, y0 + h / 2 + 10, "host", size=34, fill=BLUE, w=800, id=sc.n("hostl")))
    sc.svg(Tx(x0, y0 - 24, "5-byte delay line", size=24, fill=MUTED, w=700, id=sc.n("dl")))
    td = at(tm, "rx", "delay line", 0.4)
    sc.link("in", at(tm, "rx", "Receiving", 0.05) + 0.6, d=0.6)
    sc.fin("inl", at(tm, "rx", "Receiving", 0.05) + 0.6, y=10, d=0.4)
    for k in range(5):
        sc.pop(f"b{k}", td + 0.12 * k)
        sc.set(f"b{k}t", t0, opacity=0)
    sc.fin("dl", td, y=10, d=0.4)
    sc.link("out", td + 0.9, d=0.6)
    sc.fin("hostl", td + 1.0, y=10, d=0.4)
    te = at(tm, "rx", "checksum is dropped", 0.55)
    for k in range(4):
        sc.fin(f"b{k}t", te - 0.6 + 0.08 * k, y=0, d=0.3)
        sc.to(f"b{k}r", te + 0.1 * k, d=0.3, stroke=RED)
        sc.to(f"b{k}", te + 0.5 + 0.1 * k, d=0.5, opacity=0.22)
    sc.fin("b4t", te - 0.3, y=0, d=0.3)
    tl_ = at(tm, "rx", "last data byte", 0.62)
    sc.to("b4r", tl_, d=0.3, stroke=GREEN)
    chip(sc, "v1", xe + 20, y0 - 30, "rx_last", color=GREEN, size=24, border=GREEN)
    chip(sc, "v2", xe + 150, y0 - 30, "rx_err = 0 / 1", color=AMBER, size=24, border=AMBER)
    sc.fin("v1", tl_ + 0.2, y=12, d=0.4)
    sc.fin("v2", at(tm, "rx", "verdict", 0.68), y=12, d=0.4)
    tb = at(tm, "rx", "Bad means", 0.75)
    sc.div("bh", 180, 560, "rx_err IS SET WHEN", size=20, color=MUTED, weight=700, style="letter-spacing:.14em;")
    sc.fin("bh", tb, y=10, d=0.4)
    errs = [("CRC residue wrong", "wrong CRC", 0.78), ("RX_ER from the PHY", "error from", 0.82), ("shorter than 64 bytes", "too short", 0.88),
            ("longer than 1522 bytes", "too long", 0.9), ("FIFO overflow", "overflowed", 0.95)]
    x = 180
    for k, (txt, cue, fr) in enumerate(errs):
        chip(sc, f"e{k}", x, 610, txt, color=RED, size=26, border=RED)
        sc.fin(f"e{k}", at(tm, "rx", cue, fr), y=14, d=0.4)
        x += 60 + 15.5 * len(txt)
    picture(sc, "wv", "wave_rx_end.png", 560, 700, 430, white=True)
    sc.fin("wv", tl_ + 0.6, y=20, d=0.6)
    sc.div("wvc", 1020, 800, "simulation: RX_DV falls, the last byte<br/>arrives with rx_last", size=23, color=MUTED, weight=500, style="line-height:1.4;")
    sc.fin("wvc", tl_ + 0.9, x=20, d=0.5)
    return sc


def s_cdc(tm, t0, t1):
    sc = Scene("s6", t0, t1)
    t = tm.s("cdc", 0)
    sc.title("Three clocks, no relation", t)

    def clk(y, per, ph, n):
        d, x = f"M90 {y + 50}", 90 + ph
        d += f" H{x:.0f}"
        for k in range(n):
            d += f" V{y} H{x + per / 2:.0f} V{y + 50} H{x + per:.0f}"
            x += per
        return d

    rows = [("clk · 50 MHz · host", BLUE, 280, 60, 0, 13), ("mii_tx_clk · 25 MHz · from the PHY", AMBER, 440, 120, 37, 6),
            ("mii_rx_clk · 25 MHz · recovered from the line", CYAN, 600, 121, 83, 6)]
    for k, (lab, col, y, per, ph, n) in enumerate(rows):
        sc.svg(P(clk(y, per, ph, n), col, 4, id=sc.n(f"c{k}"), draw=True))
        sc.svg(Tx(90, y - 18, lab, size=24, fill=col, w=700, id=sc.n(f"l{k}")))
        sc.draw(f"c{k}", t + 0.4 + 0.5 * k, 1.6, e="none")
        sc.fin(f"l{k}", t + 0.3 + 0.5 * k, y=8, d=0.4)
    # Gray code column
    tg = at(tm, "cdc", "Gray coded", 0.4)
    gray = ["000", "001", "011", "010", "110", "111", "101", "100"]
    sc.div("gh", 1080, 250, "GRAY-CODED FIFO POINTER", size=20, color=MUTED, weight=700, style="letter-spacing:.14em;")
    sc.fin("gh", tg, y=10, d=0.4)
    for k, g in enumerate(gray):
        prev = gray[k - 1]
        html = "".join(f'<span style="color:{AMBER if (k and g[i] != prev[i]) else INK}">{g[i]}</span>' for i in range(3))
        sc.div(f"g{k}", 1080 + 190 * (k % 4), 300 + 90 * (k // 4), html, size=58, weight=800, font=MONO)
        sc.fin(f"g{k}", tg + 0.25 * k, y=14, d=0.35)
    note(sc, "n1", 1080, 500, "One bit changes per step, so a pointer sampled in the other domain is never off by more than one",
         at(tm, "cdc", "only one bit", 0.5), col=AMBER, w=720, size=25)
    chip(sc, "sy", 1080, 660, "2-flop synchronizers on level signals", color=CYAN, size=24, border=CYAN)
    sc.fin("sy", at(tm, "cdc", "two flop", 0.7), y=12, d=0.4)
    sc.div("sdc", 90, 760, "set_clock_groups -asynchronous -group clk -group mii_tx_clk -group mii_rx_clk", size=26, color=GREEN, weight=600,
           font=MONO, style=f"padding:16px 24px;border-radius:10px;background:{PANEL};box-shadow:0 0 0 2px {LINE};")
    sc.fin("sdc", at(tm, "cdc", "timing tool", 0.82), y=16, d=0.5)
    return sc


def s_verify(tm, t0, t1):
    sc = Scene("s7", t0, t1)
    t = tm.s("verify", 0)
    sc.title("Verification", t, sub="One self-checking testbench, RTL and gate level")
    stat(sc, "a", 110, 290, 14, "frames out", "checked nibble by nibble on the MII pins", at(tm, "verify", "14 frames", 0.12), col=AMBER, w=330, size=110)
    stat(sc, "b", 520, 290, 23, "frames in", "checked byte by byte at the host", at(tm, "verify", "23 frames", 0.2), col=CYAN, w=330, size=110)
    tb = at(tm, "verify", "8 times", 0.6)
    stat(sc, "c", 930, 290, 8, "deliberate bugs", "mutations of the RTL", tb, col=RED, w=330, size=110)
    sc.div("c2", 1060, 322, "/ 8 caught", size=38, color=GREEN, weight=800, font=MONO)
    sc.pop("c2", at(tm, "verify", "All 8", 0.8), s=0.7)
    cases = [("good 64…1522", GREEN), ("wrong address", MUTED), ("broadcast", GREEN), ("bad CRC", RED), ("runt", RED), ("RX_ER", RED),
             ("odd nibble", RED), ("oversize", RED), ("FIFO overflow", RED), ("TX underrun", RED), ("padding", GREEN), ("inter-frame gap", GREEN)]
    tc = at(tm, "verify", "Good ones", 0.3)
    x, y = 110, 590
    for k, (txt, col) in enumerate(cases):
        if x + 40 + 15 * len(txt) > 1250:
            x, y = 110, y + 70
        chip(sc, f"k{k}", x, y, txt, color=col, size=24, border=col if col != MUTED else LINE)
        sc.fin(f"k{k}", tc + 0.22 * k, y=12, d=0.35)
        x += 62 + 14.5 * len(txt)
    note(sc, "py", 1330, 560, "Expected FCS from Python's zlib.crc32: an independent CRC", at(tm, "verify", "Python", 0.48), col=CYAN, w=470, size=25)
    muts = ["wrong CRC polynomial", "gap too short", "no padding"]
    for k, m in enumerate(muts):
        sc.div(f"m{k}", 1350, 296 + 52 * k, f'<span style="color:{RED}">✗</span> {m} <span style="color:{GREEN}">→ FAIL</span>', size=24, weight=600, font=MONO)
        sc.fin(f"m{k}", at(tm, "verify", ["wrong polynomial", "short gap", "no padding"][k], 0.65 + 0.04 * k), x=20, d=0.4)
    sc.div("gl", 110, 820, f'<span style="color:{GREEN}">✓ PASS</span> on the placed-and-routed gate-level netlist', size=32, weight=700,
           style=f"padding:14px 26px;border-radius:12px;background:{PANEL2};box-shadow:0 0 0 2px {GREEN};")
    sc.fin("gl", at(tm, "verify", "same test", 0.92), y=16, d=0.5)
    return sc


def s_flow(tm, t0, t1):
    sc = Scene("s8", t0, t1)
    t = tm.s("flow", 0)
    sc.title("From Verilog to layout", t, sub="LibreLane on SKY130A, sky130_fd_sc_hd cells")
    steps = [("Verilog", INK, "takes the Verilog", 0.1), ("synthesis", AMBER, "synthesis", 0.16), ("placement", AMBER, "placement", 0.2),
             ("clock trees", AMBER, "clock trees", 0.24), ("routing", AMBER, "routing", 0.28), ("sign-off", GREEN, "sign-off", 0.32), ("GDS", INK, "sign-off", 0.36)]
    x = 760
    for k, (txt, col, cue, fr) in enumerate(steps):
        chip(sc, f"s{k}", x, 262, txt, color=col, size=22, border=col if col != INK else LINE)
        sc.fin(f"s{k}", at(tm, "flow", cue, fr) + (0.4 if k == 6 else 0), x=-16, d=0.35)
        x += 50 + 13 * len(txt)
    picture(sc, "lay", "layout_full.png", 90, 262, 610)
    sc.fin("lay", t + 0.3, y=30, d=0.8)
    sc.to("lay", t + 1.0, d=t1 - t - 1.4, e="none", scale=1.04, transformOrigin="50% 50%")
    tr = at(tm, "flow", "standard cells", 0.45, shift=-0.8)
    stat(sc, "a", 770, 360, D["stdcells"], "standard cells", f"{D['utilization'] * 100:.0f} % utilisation", tr, col=AMBER, w=300, size=76)
    stat(sc, "b", 1090, 360, D["cell_classes"]["sequential_cell"], "flip-flops", "no latches, no macros", at(tm, "flow", "flip-flops", 0.55, shift=-0.6), col=CYAN, w=300, size=76)
    td = at(tm, "flow", "on a die", 0.65)
    sc.div("die", 1400, 360, f"{D['die_um'][0]:.0f} × {D['die_um'][1]:.0f}", size=76, color=GREEN, weight=800, font=MONO, style="letter-spacing:-0.03em;")
    sc.div("dieu", 1400, 442, "µm die", size=24, color=GREEN, weight=700)
    sc.div("diel", 1400, 474, f"{D['die_mm2']:.3f} mm² · {D['wirelength_um'] / 1000:.0f} mm of wire", size=21, color=MUTED, weight=500)
    sc.fin(["die", "dieu", "diel"], td, y=18, d=0.5)
    picture(sc, "zoom", "layout_zoom.png", 770, 560, 620, 380)
    sc.fin("zoom", at(tm, "flow", "tenth of", 0.8), y=30, d=0.7)
    sc.div("zc", 1420, 700, "44 µm wide detail:<br/>cell rows, local wiring,<br/>metal 1 to 5", size=24, color=MUTED, weight=500, style="line-height:1.4;")
    sc.fin("zc", at(tm, "flow", "tenth of", 0.8) + 0.4, x=20, d=0.5)
    return sc


def s_timing(tm, t0, t1):
    sc = Scene("s9", t0, t1)
    t = tm.s("timing", 0)
    sc.title("Timing at nine corners", t, sub="Worst setup slack, host clock period 20 ns")
    names = list(WS["setup"])
    x0, y0, wmax = 400, 300, 860
    tb = at(tm, "timing", "slowest path", 0.15)
    worst = min(WS["setup"].values())
    for k, n in enumerate(names):
        v = WS["setup"][n]
        y = y0 + 58 * k
        col = AMBER if v == worst else BLUE
        sc.div(f"n{k}", 90, y + 2, n, size=24, color=INK if v == worst else MUTED, weight=600, font=MONO)
        sc.div(f"b{k}", x0, y, "", style=f"width:{wmax * v / 20:.0f}px;height:36px;border-radius:8px;background:{col};")
        sc.div(f"v{k}", x0 + wmax * v / 20 + 14, y + 2, f"+{v:.2f} ns", size=24, color=col, weight=700, font=MONO)
        sc.fin([f"n{k}", f"v{k}"], tb + 0.1 * k, x=-16, d=0.4)
        sc.ft(f"b{k}", tb + 0.1 * k, 0.7, {"scaleX": 0, "transformOrigin": "0% 50%", "opacity": 1}, {"scaleX": 1})
        sc.set(f"b{k}", t0, opacity=0)
    sc.svg(P(f"M{x0} {y0 - 14} V{y0 + 58 * 9}", MUTED, 2, id=sc.n("ax0")) + P(f"M{x0 + wmax} {y0 - 14} V{y0 + 58 * 9}", DIMC, 2, dash="6 8", id=sc.n("ax1")))
    sc.svg(Tx(x0 + wmax, y0 - 24, "20 ns", size=20, fill=MUTED, w=600, anchor="middle", font=MONO, id=sc.n("axl")))
    sc.fin(["ax0", "ax1", "axl"], tb - 0.2, y=0, d=0.4)
    note(sc, "p", 1330, 300, "Critical path: RX FIFO read pointer → read multiplexer → rx_data pins", at(tm, "timing", "out of the receive", 0.3), col=AMBER, w=500, size=25)
    stat(sc, "s", 1330, 470, worst, "ns setup slack", "slow corner: SS, 100 °C, 1.60 V", at(tm, "timing", "to spare", 0.5, shift=-0.8), col=AMBER, w=420, size=84, dec=2, pre="+")
    th = at(tm, "timing", "Hold is", 0.7)
    stat(sc, "h", 1330, 690, min(WS["hold"].values()), "ns hold slack", f"{D['hold_buffers']} hold buffers inserted", th, col=CYAN, w=420, size=84, dec=2, pre="+")
    chip(sc, "ok", 90, 850, "0 setup violations · 0 hold violations · 9 / 9 corners", color=GREEN, size=28, border=GREEN)
    sc.pop("ok", at(tm, "timing", "All nine", 0.9), s=0.8)
    return sc


def s_signoff(tm, t0, t1):
    sc = Scene("s10", t0, t1)
    t = tm.s("signoff", 0)
    sc.title("Sign-off, and what is missing", t)
    good = [("DRC, Magic", "0 errors", "Zero design rule", 0.08), ("DRC, KLayout", "0 errors", "two checkers", 0.14), ("LVS, Netgen", "circuits match", "Layout and schematic", 0.2),
            ("Antenna", "0 violations", "No antenna", 0.26), ("Setup and hold", "met at 9 corners", "No antenna", 0.3)]
    for k, (a, b, cue, fr) in enumerate(good):
        y = 270 + 100 * k
        sc.div(f"g{k}", 90, y, f'<span style="color:{GREEN};font-weight:900">✓</span>&nbsp; {a}', size=36, weight=700)
        sc.div(f"g{k}b", 520, y + 6, b, size=30, color=GREEN, weight=700, font=MONO)
        sc.fin([f"g{k}", f"g{k}b"], at(tm, "signoff", cue, fr) + (0.7 if k == 4 else 0), x=-20, d=0.45)
    gaps = [(f"{D['max_slew_violations']} slew violations", "slow corner only, at most 0.06 ns over the 0.75 ns limit", "pins exceed", 0.45),
            ("MAC only", "no analog PHY, no pad ring, no scan", "digital MAC only", 0.65),
            ("Not fabricated", "simulation and layout results, no silicon", "not fabricated", 0.85)]
    for k, (a, b, cue, fr) in enumerate(gaps):
        y = 290 + 180 * k
        sc.div(f"w{k}", 980, y, f'<span style="color:{AMBER};font-weight:900">!</span>&nbsp; {a}<div style="font-size:24px;color:{MUTED};font-weight:500;margin-top:8px">{b}</div>',
               size=36, weight=700, w=820, style=f"padding:18px 26px;border-left:6px solid {AMBER};background:{PANEL2}ee;border-radius:10px;")
        sc.fin(f"w{k}", at(tm, "signoff", cue, fr), x=24, d=0.5)
    return sc


def s_outro(tm, t0, t1):
    sc = Scene("s11", t0, t1)
    t = tm.s("outro", 0)
    picture(sc, "lay", "layout_full.png", 1180, 250, 620)
    sc.fin("lay", t, y=30, d=0.8, to=0.9)
    sc.to("lay", t + 0.8, d=t1 - t - 1.2, e="none", scale=1.05, transformOrigin="50% 50%")
    sc.title("Does Ethernet need SRAM?", t, size=66, y=250)
    sc.div("a", 80, 380, "For a MAC like this one: no.", size=56, color=AMBER, weight=900)
    sc.fin("a", at(tm, "outro", "For a MAC", 0.3), y=20, d=0.5)
    sc.div("b", 80, 480, "304 flip-flops are enough.", size=44, color=INK, weight=700)
    sc.fin("b", at(tm, "outro", "304", 0.5), y=20, d=0.5)
    sc.div("r", 80, 660, REPO, size=33, color=CYAN, weight=700, font=MONO,
           style=f"padding:16px 28px;border-radius:12px;background:{PANEL2};box-shadow:0 0 0 2px {CYAN};")
    sc.pop("r", at(tm, "outro", "GitHub", 0.8, shift=-1.2), s=0.85)
    sc.div("c", 80, 770, "Verilog · testbench · layout · timing reports", size=28, color=MUTED, weight=500)
    sc.fin("c", at(tm, "outro", "The Verilog", 0.65), y=14, d=0.5)
    return sc
