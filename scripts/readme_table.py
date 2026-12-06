"""Print the results table of the README from release/<name>/metrics.json.

  python3 scripts/readme_table.py v1.1 chip v2 v3
"""
import json
import sys

names = sys.argv[1:]
M = [json.load(open("release/%s/metrics.json" % n)) for n in names]
TITLE = {"v1.1": "Version 1.1", "chip": "Version 1.1 with pad ring", "v2": "Version 2", "v3": "Version 3"}


def worst(m, key, proc):
    v = [m[k] for k in m if k.startswith(key + "__corner:") and "_%s_" % proc in k]
    return min(v)


def total(m, key, proc=None):
    return sum(m[k] for k in m if k.startswith(key + "__corner:") and (proc is None or "_%s_" % proc in k))


def ns(v):
    return ("%+.3f ns" if abs(v) < 0.05 else "%+.2f ns") % v


def row(label, f):
    print("| %s | %s |" % (label, " | ".join(f(m) for m in M)))


print("| | " + " | ".join(TITLE.get(n, n) for n in names) + " |")
print("|---|" + "---|" * len(names))
row("Die", lambda m: "%.2f mm²" % (m["design__die__area"] / 1e6))
row("Standard cells", lambda m: "{:,}".format(m["design__instance__count__stdcell"]).replace(",", " "))
row("Flip-flops", lambda m: "{:,}".format(m["design__instance__count__class:sequential_cell"]).replace(",", " "))
row("SRAM macros", lambda m: str(m.get("design__instance__count__macros", 0)))
for proc, name in (("tt", "typical (25 °C, 1.80 V)"), ("ss", "slow (100 °C, 1.60 V)"), ("ff", "fast (−40 °C, 1.95 V)")):
    row("Worst setup slack, " + name, lambda m: ns(worst(m, "timing__setup__ws", proc)))
for proc, name in (("tt", "typical"), ("ss", "slow"), ("ff", "fast")):
    row("Worst hold slack, " + name, lambda m: ns(worst(m, "timing__hold__ws", proc)))
row("Paths that miss setup (slow corners / others)", lambda m: "%d / %d" % (
    max(m[k] for k in m if k.startswith("timing__setup_vio__count__corner:") and "_ss_" in k),
    max(m[k] for k in m if k.startswith("timing__setup_vio__count__corner:") and "_ss_" not in k)))
row("Paths that miss hold (all corners)", lambda m: "%d" % max(
    m[k] for k in m if k.startswith("timing__hold_vio__count__corner:")))
row("DRC: Magic / KLayout", lambda m: "%d / %d" % (m["magic__drc_error__count"], m["klayout__drc_error__count"]))
row("LVS differences", lambda m: "%d" % m["design__lvs_error__count"])
row("Antenna violations", lambda m: "%d" % m["antenna__violating__nets"])
row("Power, typical corner", lambda m: "%.0f mW" % (m["power__total"] * 1000))
row("Wire length", lambda m: "%.2f m" % (m["route__wirelength"] / 1e6))
