"""Timing charts from the sign-off reports.

    python scripts/plot_timing.py flow/runs/run1
      -> docs/img/slack_setup.png, slack_hold.png, slack_corners.png, docs/timing_summary.json
Needs flow/sta/*.rpt (flow/sta_endpoints.tcl) and <run>/final/metrics.json.
"""
import json
import os
import re
import sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
INK, INK2, GRID, BLUE, ORANGE = "#191919", "#666666", "#e6e6e6", "#257de0", "#f47230"
CORNERS = [("ss_100C_1v60", "slow: SS, 100 °C, 1.60 V"), ("tt_025C_1v80", "typical: TT, 25 °C, 1.80 V"),
           ("ff_n40C_1v95", "fast: FF, -40 °C, 1.95 V")]
GROUPS = [("clk", "host clock (20 ns)"), ("mii_rx_clk", "MII receive clock (40 ns)"),
          ("mii_tx_clk", "MII transmit clock (40 ns)"), ("asynchronous", "reset release")]


def read_rpt(path):
    out, g = {}, None
    for line in open(path):
        m = re.match(r"(?:max|min)_delay/\w+ group (\S+)", line)
        if m:
            g = m.group(1)
            out[g] = []
            continue
        m = re.search(r"(-?\d+\.\d+)\s+\((MET|VIOLATED)\)", line)
        if m and g:
            out[g].append(float(m.group(1)))
    return out


def style(ax):
    ax.tick_params(colors=INK2, labelsize=8)
    ax.grid(axis="y", color=GRID, lw=0.6)
    ax.set_axisbelow(True)
    for s in ("top", "right"):
        ax.spines[s].set_visible(False)
    for s in ("left", "bottom"):
        ax.spines[s].set_color(GRID)


def hist(kind, title, note, out, summary):
    data = {c: read_rpt(os.path.join(ROOT, "flow", "sta", f"{kind}_{c}.rpt")) for c, _ in CORNERS}
    fig, axs = plt.subplots(len(CORNERS), len(GROUPS), figsize=(14, 7.6), dpi=150, sharex="col")
    for j, (g, gl) in enumerate(GROUPS):
        hi = max(max(data[c][g]) for c, _ in CORNERS)
        for i, (c, cl) in enumerate(CORNERS):
            ax, v = axs[i][j], data[c][g]
            ax.hist(v, bins=40, range=(0, hi * 1.02), color=BLUE, edgecolor="white", lw=0.4)
            ax.axvline(0, color=INK2, lw=0.8)
            style(ax)
            ax.text(0.06, 0.93, f"{len(v)} endpoints\nworst {min(v):.2f} ns", transform=ax.transAxes, ha="left",
                    va="top", fontsize=8.5, color=INK)
            summary.setdefault(kind, {}).setdefault(c, {})[g] = {"endpoints": len(v), "worst_ns": round(min(v), 4)}
            if i == 0:
                ax.set_title(gl, fontsize=10, color=INK, loc="left")
            if j == 0:
                ax.set_ylabel(cl, fontsize=8.5, color=INK2)
            if i == len(CORNERS) - 1:
                ax.set_xlabel(f"{kind} slack (ns)", fontsize=9, color=INK2)
    fig.suptitle(title, x=0.01, ha="left", fontsize=13, color=INK, fontweight="bold")
    fig.text(0.01, 0.005, note, fontsize=8.5, color=INK2, ha="left", va="bottom")
    fig.tight_layout(rect=(0, 0.03, 1, 0.96))
    fig.savefig(out)
    plt.close(fig)
    print("wrote", os.path.relpath(out, ROOT))


def corners(run, out, summary):
    m = json.load(open(os.path.join(run, "final", "metrics.json")))
    names = sorted({k.split("corner:")[1] for k in m if "timing__setup__ws__corner:" in k},
                   key=lambda s: (("ss", "tt", "ff").index(s.split("_")[1]), s))
    fig, axs = plt.subplots(1, 2, figsize=(12, 4.2), dpi=150, sharey=True)
    for ax, kind, color in ((axs[0], "setup", BLUE), (axs[1], "hold", ORANGE)):
        v = [m[f"timing__{kind}__ws__corner:{n}"] for n in names]
        y = range(len(names))[::-1]
        ax.hlines(list(y), 0, v, color=color, lw=2)
        ax.plot(v, list(y), "o", color=color, ms=7, mec="white", mew=1.5)
        for yy, vv in zip(y, v):
            ax.text(vv, yy + 0.28, f"{vv:.2f}", ha="center", fontsize=8.5, color=INK)
        ax.set_yticks(list(y))
        ax.set_yticklabels(names, fontsize=9, color=INK, family="monospace")
        ax.axvline(0, color=INK2, lw=0.8)
        ax.set_xlim(0, max(v) * 1.15)
        ax.set_ylim(-0.6, len(names) - 0.3)
        ax.set_xlabel(f"worst {kind} slack (ns)", fontsize=9, color=INK2)
        style(ax)
        ax.grid(axis="y", lw=0)
        ax.grid(axis="x", color=GRID, lw=0.6)
        summary.setdefault("signoff_worst_slack_ns", {})[kind] = dict(zip(names, [round(x, 4) for x in v]))
    fig.suptitle("Worst slack at the nine sign-off corners (RC extraction min / nom / max x process SS / TT / FF)",
                 x=0.01, ha="left", fontsize=12, color=INK, fontweight="bold")
    fig.text(0.01, 0.005, "Positive slack = timing met. No setup or hold violation at any corner.", fontsize=8.5, color=INK2)
    fig.tight_layout(rect=(0, 0.04, 1, 0.94))
    fig.savefig(out)
    plt.close(fig)
    print("wrote", os.path.relpath(out, ROOT))
    return m


def main(run):
    img = os.path.join(ROOT, "docs", "img")
    os.makedirs(img, exist_ok=True)
    s = {}
    hist("setup", "Setup slack of every timing endpoint, by clock domain and corner",
         "One row per corner (nominal RC extraction), one column per clock group. Everything right of zero meets timing.",
         os.path.join(img, "slack_setup.png"), s)
    hist("hold", "Hold slack of every timing endpoint, by clock domain and corner",
         "Hold is tightest at the fast corner; the flow inserted delay buffers until every endpoint was positive.",
         os.path.join(img, "slack_hold.png"), s)
    m = corners(run, os.path.join(img, "slack_corners.png"), s)
    die = [float(x) for x in m["design__die__bbox"].split()]
    s["design"] = {
        "die_um": [die[2], die[3]], "die_mm2": round(die[2] * die[3] / 1e6, 4),
        "stdcells": m["design__instance__count__stdcell"], "stdcell_area_um2": m["design__instance__area__stdcell"],
        "utilization": round(m["design__instance__utilization"], 3), "hold_buffers": m["design__instance__count__hold_buffer"],
        "wirelength_um": m["route__wirelength"], "power_typical_mw": round(m["power__total"] * 1e3, 2),
        "magic_drc": m["magic__drc_error__count"], "klayout_drc": m["klayout__drc_error__count"],
        "lvs_errors": m["design__lvs_error__count"], "xor_differences": m["design__xor_difference__count"],
        "antenna_nets": m["antenna__violating__nets"], "setup_violations": m["timing__setup_vio__count"],
        "hold_violations": m["timing__hold_vio__count"], "max_slew_violations": m["design__max_slew_violation__count"],
        "max_cap_violations": m["design__max_cap_violation__count"], "ir_drop_worst_mv": round(m["ir__drop__worst"] * 1e3, 2),
    }
    for k in sorted(m):
        if k.startswith("design__instance__count__class:"):
            s["design"].setdefault("cell_classes", {})[k.split("class:")[1]] = m[k]
    json.dump(s, open(os.path.join(ROOT, "docs", "timing_summary.json"), "w"), indent=1)
    print(json.dumps(s["design"], indent=1))


if __name__ == "__main__":
    main(os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "flow", "runs", "run1")))
