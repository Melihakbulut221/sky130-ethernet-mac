"""Draw interface timing diagrams from the simulation waveform (tb/out/eth.vcd).

    python scripts/plot_waves.py        -> docs/img/wave_*.png
"""
import os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"
C_HOST, C_MII, C_CLK = "#257de0", "#f47230", "#666666"


def read_vcd(path):
    ids, sig, t = {}, {}, 0
    with open(path) as f:
        for line in f:
            p = line.split()
            if not p:
                continue
            if p[0] == "$var":
                ids[p[3]] = p[4]
                sig[p[4]] = []
            elif p[0][0] == "#":
                t = int(p[0][1:]) / 1000.0          # ps -> ns
            elif p[0][0] == "b" and len(p) == 2 and p[1] in ids:
                v = p[0][1:]
                sig[ids[p[1]]].append((t, int(v, 2) if set(v) <= {"0", "1"} else None))
            elif p[0][0] in "01xz" and p[0][1:] in ids:
                sig[ids[p[0][1:]]].append((t, int(p[0][0]) if p[0][0] in "01" else None))
    return sig


def value_at(tr, t):
    v = None
    for tt, vv in tr:
        if tt > t:
            break
        v = vv
    return v


def edges(tr, level, after=0.0):
    prev = None
    for t, v in tr:
        if v == level and prev != level and t >= after:
            yield t
        prev = v


def draw(sig, rows, t0, t1, title, note, out, marks=()):
    fig, ax = plt.subplots(figsize=(13, 0.62 * len(rows) + 1.5), dpi=150)
    n = len(rows)
    for i, (name, label, kind, color) in enumerate(rows):
        y = n - 1 - i
        tr = [(t, v) for t, v in sig[name] if t0 <= t <= t1]
        tr = [(t0, value_at(sig[name], t0))] + tr + [(t1, None)]
        if kind == "bit":
            xs, ys = [], []
            for (ta, va), (tb, _) in zip(tr, tr[1:]):
                xs += [ta, tb]
                ys += [y + 0.1 + 0.6 * (va or 0)] * 2
            ax.plot(xs, ys, color=color, lw=1.4, solid_joinstyle="miter")
        else:
            for (ta, va), (tb, _) in zip(tr, tr[1:]):
                if tb - ta <= 0:
                    continue
                ax.fill_between([ta, tb], y + 0.1, y + 0.7, facecolor=color, alpha=0.13, edgecolor=color, lw=1.0)
                if va is not None and (tb - ta) > (t1 - t0) / 75:
                    ax.text((ta + tb) / 2, y + 0.4, "%X" % va, ha="center", va="center", fontsize=7.5,
                            color=INK, family="monospace", clip_on=True)
        ax.text(t0 - (t1 - t0) * 0.012, y + 0.4, label, ha="right", va="center", fontsize=9.5, color=INK, family="monospace")
    for t, text in marks:
        ax.axvline(t, color=INK2, lw=0.8, ls=(0, (4, 3)), zorder=0)
        ax.text(t, n + 0.05, text, ha="center", va="bottom", fontsize=8.5, color=INK2)
    ax.set_xlim(t0, t1)
    ax.set_ylim(-0.1, n + 0.45)
    ax.set_yticks([])
    ax.set_xlabel("time (ns)", color=INK2, fontsize=9)
    ax.tick_params(colors=INK2, labelsize=8)
    ax.grid(axis="x", color=GRID, lw=0.6)
    ax.set_axisbelow(True)
    for s in ("top", "right", "left"):
        ax.spines[s].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    fig.suptitle(title, x=0.01, ha="left", fontsize=12.5, color=INK, fontweight="bold")
    fig.text(0.01, 0.005, note, fontsize=8.5, color=INK2, ha="left", va="bottom")
    fig.tight_layout(rect=(0.03, 0.03, 1, 0.97))
    fig.savefig(out)
    plt.close(fig)
    print("wrote", os.path.relpath(out, ROOT))


def main():
    sig = read_vcd(os.path.join(ROOT, "tb", "out", "eth.vcd"))
    img = os.path.join(ROOT, "docs", "img")
    os.makedirs(img, exist_ok=True)

    tx_rows = [("clk", "clk", "bit", C_CLK), ("tx_valid", "tx_valid", "bit", C_HOST), ("tx_ready", "tx_ready", "bit", C_HOST),
               ("tx_last", "tx_last", "bit", C_HOST), ("tx_data", "tx_data[7:0]", "bus", C_HOST),
               ("tx_clk", "mii_tx_clk", "bit", C_CLK), ("mii_tx_en", "mii_tx_en", "bit", C_MII),
               ("mii_txd", "mii_txd[3:0]", "bus", C_MII), ("mii_tx_er", "mii_tx_er", "bit", C_MII)]
    en_up = list(edges(sig["mii_tx_en"], 1))
    en_dn = list(edges(sig["mii_tx_en"], 0, after=en_up[0]))
    v0 = next(edges(sig["tx_valid"], 1))
    draw(sig, tx_rows, v0 - 60, en_up[0] + 1000,
         "Transmit, start of frame: host byte stream to MII",
         "Blue: host side (50 MHz). Orange: MII side (25 MHz, low nibble first). The preamble (15 x 5, then D) gives the FIFO time to fill.",
         os.path.join(img, "wave_tx_start.png"),
         marks=[(en_up[0], "TX_EN"), (en_up[0] + 16 * 40, "first data nibble")])
    draw(sig, tx_rows[5:], en_dn[0] - 520, en_up[1] + 200,
         "Transmit, end of frame: FCS and inter-frame gap",
         "The last 8 nibbles are the CRC-32. TX_EN then stays low for at least 96 bit times (24 clock cycles) before the next preamble.",
         os.path.join(img, "wave_tx_end.png"),
         marks=[(en_dn[0] - 320, "FCS"), (en_dn[0], "gap starts"), (en_up[1], "next frame")])

    rx_rows = [("rx_clk", "mii_rx_clk", "bit", C_CLK), ("mii_rx_dv", "mii_rx_dv", "bit", C_MII),
               ("mii_rxd", "mii_rxd[3:0]", "bus", C_MII), ("mii_rx_er", "mii_rx_er", "bit", C_MII),
               ("clk", "clk", "bit", C_CLK), ("rx_valid", "rx_valid", "bit", C_HOST), ("rx_ready", "rx_ready", "bit", C_HOST),
               ("rx_data", "rx_data[7:0]", "bus", C_HOST), ("rx_last", "rx_last", "bit", C_HOST), ("rx_err", "rx_err", "bit", C_HOST)]
    dv_up = list(edges(sig["mii_rx_dv"], 1))
    dv_dn = list(edges(sig["mii_rx_dv"], 0, after=dv_up[0]))
    rv = next(edges(sig["rx_valid"], 1))
    draw(sig, rx_rows, dv_up[0] - 80, rv + 500,
         "Receive, start of frame: MII to host byte stream",
         "The first byte reaches the host 5 byte times after it arrived, because the last 4 bytes of a frame (the FCS) are held back and stripped.",
         os.path.join(img, "wave_rx_start.png"),
         marks=[(dv_up[0], "RX_DV"), (rv, "first byte at host")])
    last = next(edges(sig["rx_last"], 1, after=dv_dn[0]))
    draw(sig, rx_rows, dv_dn[0] - 520, last + 200,
         "Receive, end of frame: FCS check and the last byte",
         "When RX_DV falls the CRC residue is compared and the held-back last data byte is released with rx_last (and rx_err if the frame was bad).",
         os.path.join(img, "wave_rx_end.png"),
         marks=[(dv_dn[0], "RX_DV falls"), (last, "rx_last")])

    oe_up = next(edges(sig["mdio_oe"], 1))
    md_rows = [("mdc", "mdc", "bit", C_CLK), ("mdio_oe", "mdio_oe", "bit", C_HOST), ("mdio_line", "mdio", "bit", C_MII)]
    draw(sig, md_rows, oe_up - 1500, oe_up + 65 * 640,
         "MDIO read of PHY 5, register 2 (clause 22 frame)",
         "32 ones, start 01, opcode 10, PHY and register address from the MAC; it then releases the line and the PHY answers 0xC0DE. MDC = clk / 32.",
         os.path.join(img, "wave_mdio_read.png"),
         marks=[(oe_up + 32 * 640, "start"), (oe_up + 46 * 640, "MAC releases, PHY answers")])


if __name__ == "__main__":
    main()
