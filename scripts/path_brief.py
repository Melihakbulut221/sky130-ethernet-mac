"""One line per cell of a path in a sign-off timing report.

  python3 scripts/path_brief.py flow/runs/<tag> <start regex> <end regex> [corner] [max|min]

Start and end are matched against register names (the net on the Q pin) or port names.
"""
import glob
import re
import sys

run, s_rx, e_rx = sys.argv[1], re.compile(sys.argv[2]), re.compile(sys.argv[3])
corner = sys.argv[4] if len(sys.argv) > 4 else "max_ss_100C_1v60"
kind = sys.argv[5] if len(sys.argv) > 5 else "max"
nl = open(glob.glob(run + "/final/nl/*.nl.v")[0]).read()
q = {}
for m in re.finditer(r"^ (sky130_fd_sc_hd__s?df\w+) (\S+)\s+\((.*?)\);", nl, re.M | re.S):
    mm = re.search(r"\.Q\(\s*(.*?)\s*\)", m.group(3))
    q[m.group(2).lstrip("\\")] = mm.group(1).replace("\\", "").strip() if mm else "?"
text = open(glob.glob("%s/*-openroad-stapostpnr/%s/%s.rpt" % (run, corner, kind))[0]).read()
for blk in text.split("Startpoint: ")[1:]:
    s = blk.split()[0]
    e = re.search(r"Endpoint: (\S+)", blk[:600]).group(1)
    if not (s_rx.search(q.get(s, s)) and e_rx.search(q.get(e, e))):
        continue
    print(q.get(s, s), "->", q.get(e, e))
    for line in blk.splitlines():
        m = re.match(r"\s*(\d+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+) ([v^]) (\S+) \((\S+)\)", line)
        if m:
            print("  fo %3s cap %.3f slew %.2f d %.2f t %6.2f %s %s" % (
                m.group(1), float(m.group(2)), float(m.group(3)), float(m.group(4)), float(m.group(5)),
                m.group(7), m.group(8).replace("sky130_fd_sc_hd__", "")))
        elif re.search(r"slack|data required time|data arrival time|clock \S+ \((rise|fall) edge\)|external delay", line):
            print("  " + " ".join(line.split()))
    break
