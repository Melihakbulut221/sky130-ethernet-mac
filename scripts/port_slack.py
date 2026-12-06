"""Slack of the paths that end (or start) at ports matching a pattern, per corner.

  python3 scripts/port_slack.py flow/runs/<tag> <port regex> [corner ...]
"""
import glob
import re
import sys

run, pat = sys.argv[1], re.compile(sys.argv[2])
corners = sys.argv[3:] or ["max_ss_100C_1v60", "max_tt_025C_1v80", "max_ff_n40C_1v95"]
for c in corners:
    for kind in ("max", "min"):
        text = open(glob.glob("%s/*-openroad-stapostpnr/%s/%s.rpt" % (run, c, kind))[0]).read()
        worst = {}
        for blk in text.split("Startpoint: ")[1:]:
            head = blk[:600]
            s = head.split()[0]
            e = re.search(r"Endpoint: (\S+)", head).group(1)
            g = re.search(r"Path Group: (\S+)", head)
            port = e if pat.search(e) else (s if pat.search(s) else None)
            if port is None:
                continue
            m = re.search(r"([-\d.]+)\s+slack", blk)
            if not m:
                continue
            k = (re.sub(r"\[\d+\]", "[*]", port), g.group(1) if g else "?")
            worst[k] = min(worst.get(k, 1e9), float(m.group(1)))
        for (p, g), w in sorted(worst.items()):
            print("%-18s %-4s %-18s %-12s %7.3f" % (c, kind, p, g, w))
