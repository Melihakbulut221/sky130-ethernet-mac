"""Group the paths of a sign-off timing report by the registers they start and end at.

  python3 scripts/timing_by_reg.py flow/runs/<tag> [corner] [max|min] [slack limit]

Flip-flop instance names of the final netlist (_12345_) are replaced by the name of the net
on their Q pin, which is the RTL register name, and bit indices are folded into [*].
Default: max_ss_100C_1v60, setup (max), paths with slack below 0.3 ns.
"""
import collections
import glob
import re
import sys

run = sys.argv[1]
corner = sys.argv[2] if len(sys.argv) > 2 else "max_ss_100C_1v60"
kind = sys.argv[3] if len(sys.argv) > 3 else "max"
limit = float(sys.argv[4]) if len(sys.argv) > 4 else 0.3

nl = open(glob.glob(run + "/final/nl/*.nl.v")[0]).read()
q = {}
for m in re.finditer(r"^ (sky130_fd_sc_hd__s?df\w+) (\S+)\s+\((.*?)\);", nl, re.M | re.S):
    mm = re.search(r"\.Q\(\s*(.*?)\s*\)", m.group(3))
    q[m.group(2).lstrip("\\")] = mm.group(1).replace("\\", "").strip() if mm else "?"


def base(n):
    return re.sub(r"\[\d+\]", "[*]", q.get(n, n))


sta = glob.glob("%s/*-openroad-stapostpnr/%s/%s.rpt" % (run, corner, kind))[0]
paths = re.findall(r"Startpoint: (\S+).*?\nEndpoint: (\S+).*?\nPath Group: (\S+).*?([-\d.]+)\s+slack",
                   open(sta).read(), re.S)
agg = collections.OrderedDict()
for s, e, g, sl in paths:
    k = (g, base(s), base(e))
    worst, n = agg.get(k, (1e9, 0))
    agg[k] = (min(worst, float(sl)), n + 1)
print("%s %s: %d paths in the report" % (corner, kind, len(paths)))
for (g, s, e), (worst, n) in sorted(agg.items(), key=lambda kv: kv[1][0]):
    if worst < limit:
        print("%-12s %-42s -> %-42s %7.2f  x%d" % (g, s[:42], e[:42], worst, n))
