"""Write the scan test vectors from the chain order that the flow's scan step recorded.

  python3 scripts/scan_vectors.py flow/runs/<tag> [prefix]

Reads <run>/*-eth-scaninsert/scan_chains.json and writes tb/vec/<prefix>_len.hex (chain lengths)
and tb/vec/<prefix>_rst_<n>.bin (prefix: scan for version 2, scan3 for version 3): the value each flip-flop holds after reset, in the order the
bits leave the chain (last flip-flop first; x for flip-flops without a reset).
"""
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
run = sys.argv[1]
prefix = sys.argv[2] if len(sys.argv) > 2 else "scan"
rep = json.load(open(glob.glob(os.path.join(run, "*-eth-scaninsert", "scan_chains.json"))[0]))
vec = os.path.join(ROOT, "tb", "vec")
with open(os.path.join(vec, prefix + "_len.hex"), "w") as f:
    for c in rep["chains"]:
        f.write("%04x\n" % c["length"])
for k, c in enumerate(rep["chains"]):
    with open(os.path.join(vec, "%s_rst_%d.bin" % (prefix, k)), "w") as f:
        for flop in reversed(c["order"]):
            f.write(flop["reset"] + "\n")
    print("chain %s: %d flip-flops, clock %s" % (c["name"], c["length"], c["clock_net"]))
print("not scanned:", len(rep["not_scanned"]))
