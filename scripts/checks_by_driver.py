"""Group the slew / capacitance violations of a sign-off corner by the cell that drives the net.

  python3 scripts/checks_by_driver.py flow/runs/<tag> [corner]

Reads checks.rpt of the post-route timing step and the final netlist. For every violating pin
the net and its driver are looked up; the output is one line per kind of driver (instance
names with their numbers removed), with the count and the worst value.
"""
import collections
import glob
import re
import sys

run = sys.argv[1]
corner = sys.argv[2] if len(sys.argv) > 2 else "max_ss_100C_1v60"
nl = open(glob.glob(run + "/final/nl/*.nl.v")[0]).read()
OUT = {"X", "Y", "Q", "Q_N", "HI", "LO", "COUT", "SUM"}
pin_net, driver = {}, {}
for m in re.finditer(r"^ (\S+) (\S+)\s+\((.*?)\);", nl, re.M | re.S):
    typ, inst = m.group(1), m.group(2).lstrip("\\")
    for p, n in re.findall(r"\.(\w+)\(\s*(.*?)\s*\)", m.group(3)):
        n = n.replace("\\", "").strip()
        pin_net[inst + "/" + p] = n
        if p in OUT or p.startswith("dout"):
            driver[n] = (typ.replace("sky130_fd_sc_hd__", ""), inst)

rpt = open(glob.glob("%s/*-openroad-stapostpnr/%s/checks.rpt" % (run, corner))[0]).read()
for kind in ("max slew", "max capacitance"):
    m = re.search(r"\n%s\n\nPin.*?\n-+\n(.*?)\n\n" % kind, rpt, re.S)
    agg = collections.OrderedDict()
    nets = set()
    for line in (m.group(1).splitlines() if m else []):
        f = line.split()
        if len(f) < 4 or "VIOLATED" not in line:
            continue
        pin, val = f[0], float(f[2])
        net = pin_net.get(pin, pin)
        typ, inst = driver.get(net, ("port", net))
        key = (typ, re.sub(r"\d+", "#", inst))
        worst, n, ns = agg.get(key, (0.0, 0, set()))
        ns.add(net)
        agg[key] = (max(worst, val), n + 1, ns)
        nets.add(net)
    print("%s, %s: %d pins on %d nets" % (kind, corner, sum(v[1] for v in agg.values()), len(nets)))
    for (typ, inst), (worst, n, ns) in sorted(agg.items(), key=lambda kv: -kv[1][1])[:25]:
        print("  %-18s %-34s pins %4d  nets %4d  worst %.3f" % (typ, inst[:34], n, len(ns), worst))
