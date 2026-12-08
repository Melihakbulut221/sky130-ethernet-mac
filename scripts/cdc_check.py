"""Structural check of the clock domain crossings and of the resets, on the placed-and-routed
netlist.

  python3 scripts/cdc_check.py flow/runs/<tag> [--lib <liberty file>] [--out <report>]

For every flip-flop the clock pin is traced back to the clock pins of the block, which gives
its domain (the two transmit clocks share one domain behind the clock multiplexer). Then the
logic in front of every data input is traced back to the flip-flops it starts from, with
test_mode and scan_en at 0 (multiplexer inputs that only the scan test selects are not
followed). A flip-flop that sees a flip-flop of another domain is a crossing, and it must be
one of these:

  synchronizer   the data input comes from exactly one flip-flop, through buffers only, and
                 the output goes to exactly one flip-flop of the same domain, again through
                 buffers only: the first stage of a two-flip-flop synchronizer. Nothing else
                 may use the first stage, and it drives no output pin.
  stable source  every other-domain flip-flop in front of the data input belongs to a
                 register that is stable by design when it is used: the memory of an
                 asynchronous FIFO (read with a pointer that was synchronized after the word
                 was written), or a configuration register of the host (written while the
                 direction it controls is switched off; see docs/integration.md). The script
                 cannot prove that such a register is stable; it checks that nothing else
                 crosses. The registers are listed in STABLE below, each with its reason.

Anything else fails the check. What a structural check cannot see: that the FIFO pointers
are Gray coded, and that the software keeps the rule for the configuration registers.

Resets: the asynchronous reset or set pin of every flip-flop must come from the reset
synchronizer of its own clock domain (or from rst_n itself, for the synchronizers).

Exit status 0 if nothing fails.
"""
import glob
import itertools
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fault_sim import liberty_cells, parse_function, read_netlist, TOP  # noqa: E402

DOMAIN = {"clk": "host", "gmii_tx_clk": "tx", "clk125": "tx", "gmii_rx_clk": "rx"}
TEST_OFF = {"test_mode": 0, "scan_en": 0}

# Registers that may be read from another clock domain without a synchronizer, and why.
FIFO = "FIFO memory"
CONFIG = "configuration"
STABLE = [
    (r"^u_(tx|rx|pq|vd)_fifo\.mem\[", FIFO),
    (r"^c_(gmii|half|fc_rx|fc_tx|hash|multi|promisc|eee)$", CONFIG),
    (r"^(mac_addr|ex_addr|ex_en|hash|lpi_idle|lpi_wake)\[", CONFIG),
]


def eval_fn(ast, v):
    k = ast[0]
    if k == "var":
        return v[ast[1]]
    if k == "const":
        return ast[1]
    if k == "not":
        return 1 - eval_fn(ast[1], v)
    a, b = eval_fn(ast[1], v), eval_fn(ast[2], v)
    return a & b if k == "and" else a | b if k == "or" else a ^ b


def main():
    args = sys.argv[1:]
    opt = {"--lib": None, "--out": None}
    pos = []
    while args:
        a = args.pop(0)
        if a in opt:
            opt[a] = args.pop(0)
        else:
            pos.append(a)
    run = pos[0]
    lib_path = opt["--lib"] or glob.glob("/pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib")[0]
    ports, insts, assigns = read_netlist(os.path.join(run, "final", "nl", TOP + ".nl.v"))
    lib = liberty_cells(lib_path, sorted({t for t, _, _ in insts if t.startswith("sky130_fd_sc_hd__")}))
    chains = json.load(open(glob.glob(os.path.join(run, "*-eth-scaninsert", "scan_chains.json"))[0]))
    reg_name = {f["name"]: f["q"] for c in chains["chains"] for f in c["order"]}

    driver = {}                 # net -> (kind, instance index or name)
    flops = []                  # (name, type, pins)
    gates = []                  # (type, name, pins, out pin)
    ast = {}
    for typ, name, pins in insts:
        if typ.startswith("sky130_sram"):
            for p, v in pins.items():
                if p.startswith("dout"):
                    for x in v:
                        driver[x] = ("memory", name)
            continue
        cell = lib[typ]
        if "CLK" in cell["in"]:
            driver[pins["Q"]] = ("flop", len(flops))
            flops.append((name, typ, pins))
            continue
        for out, fn in cell["out"].items():
            if pins.get(out):
                if (typ, out) not in ast:
                    ast[(typ, out)] = parse_function(fn)
                driver[pins[out]] = ("gate", len(gates))
                gates.append((typ, name, pins, out))
    alias = {a: b for a, b in assigns}

    # constants with the test pins off
    const = dict(TEST_OFF)

    def value(net):
        """0, 1 or None for a net, with test_mode and scan_en at 0."""
        if net in const:
            return const[net]
        if net in alias:
            const[net] = value(alias[net])
            return const[net]
        d = driver.get(net)
        const[net] = None                                   # also stops loops through memories
        if d and d[0] == "gate":
            typ, name, pins, out = gates[d[1]]
            ins = lib[typ]["in"]
            vals = [value(pins[p]) for p in ins]
            free = [p for p, v in zip(ins, vals) if v is None]
            if len(free) <= 6:
                res = set()
                for combo in itertools.product((0, 1), repeat=len(free)):
                    v = dict(zip(ins, vals))
                    v.update(zip(free, combo))
                    res.add(eval_fn(ast[(typ, out)], v))
                if len(res) == 1:
                    const[net] = res.pop()
        return const[net]

    def relevant_inputs(g):
        """Input pins of a gate that can change its output, given the constants."""
        typ, name, pins, out = gates[g]
        ins = lib[typ]["in"]
        vals = {p: value(pins[p]) for p in ins}
        free = [p for p in ins if vals[p] is None]
        rel = []
        for p in free:
            others = [q for q in free if q != p]
            for combo in itertools.product((0, 1), repeat=len(others)):
                v = dict(vals)
                v.update(zip(others, combo))
                v[p] = 0
                a = eval_fn(ast[(typ, out)], v)
                v[p] = 1
                if a != eval_fn(ast[(typ, out)], v):
                    rel.append(p)
                    break
        return rel

    rel_cache = {}

    def cone(net):
        """Start points of the logic in front of a net: set of ("flop", i) / ("port", name) /
        ("memory", name), and whether only buffers and inverters lie in between."""
        starts, only_buf = set(), True
        stack, seen = [net], set()
        while stack:
            x = stack.pop()
            if x in seen:
                continue
            seen.add(x)
            if value(x) is not None:
                continue
            if x in alias:
                stack.append(alias[x])
                continue
            d = driver.get(x)
            if d is None:
                if x in ports:
                    starts.add(("port", x))
                continue
            if d[0] != "gate":
                starts.add(d)
                continue
            if d[1] not in rel_cache:
                rel_cache[d[1]] = relevant_inputs(d[1])
            typ, name, pins, out = gates[d[1]]
            if len(lib[typ]["in"]) > 1:
                only_buf = False
            for p in rel_cache[d[1]]:
                stack.append(pins[p])
        return starts, only_buf

    def clock_domain(net):
        roots, stack, seen = set(), [net], set()
        while stack:
            x = stack.pop()
            if x in seen:
                continue
            seen.add(x)
            x = alias.get(x, x)
            d = driver.get(x)
            if d is None:
                if x in ports:
                    roots.add(DOMAIN.get(x, x))
            elif d[0] == "gate":
                typ, name, pins, out = gates[d[1]]
                stack += [pins[p] for p in lib[typ]["in"]]
            else:
                roots.add("?" + d[0])
        roots.discard("test_mode")          # select of the clock multiplexer
        roots.discard("?flop")              # its other select: the speed bit of the host
        return "+".join(sorted(roots)) or "none"

    def name_of(i):
        name, typ, pins = flops[i]
        return reg_name.get(name) or pins["Q"]

    dom = [clock_domain(pins["CLK"]) for _, _, pins in flops]
    counts = {}
    for x in dom:
        counts[x] = counts.get(x, 0) + 1

    # loads of every flip-flop output, for the "nothing else uses the first stage" rule
    fan = {}                     # flop index -> set of flop indices whose D cone starts there
    cones = []
    for i, (name, typ, pins) in enumerate(flops):
        starts, only_buf = cone(pins["D"])
        cones.append((starts, only_buf))
        for s in starts:
            if s[0] == "flop":
                fan.setdefault(s[1], set()).add(i)
    out_ports = {}               # flop index -> output ports its value reaches (first stages must not)
    for p, d in ports.items():
        if d == "output":
            for s in cone(p)[0]:
                if s[0] == "flop":
                    out_ports.setdefault(s[1], set()).add(p)

    sync, stable, bad = [], {}, []
    for i, (name, typ, pins) in enumerate(flops):
        starts, only_buf = cones[i]
        other = {s for s in starts if s[0] == "flop" and dom[s[1]] != dom[i]}
        if not other:
            continue
        reg = name_of(i)
        if len(starts) == 1 and only_buf:
            pair = "%s -> %s" % (dom[next(iter(other))[1]], dom[i])
            loads = fan.get(i, set())
            second = next(iter(loads)) if len(loads) == 1 else None
            ok = (second is not None and dom[second] == dom[i] and cones[second][1] and len(cones[second][0]) == 1
                  and i not in out_ports)
            if ok:
                sync.append((pair, reg))
            else:
                bad.append((pair, reg, "one source, but the first stage has %d loads" % len(loads)))
            continue
        for s in other:
            src = name_of(s[1])
            pair = "%s -> %s" % (dom[s[1]], dom[i])
            why = next((w for rx, w in STABLE if re.search(rx, src)), None)
            if why:
                e = stable.setdefault((why, pair, re.sub(r"\[\d+\]", "[*]", src)), [set(), set()])
                e[0].add(src)
                e[1].add(reg)
            else:
                bad.append((pair, reg, "reads %s, which is neither synchronized nor listed as stable" % src))

    # resets
    reset_bad, reset_ok = [], 0
    for i, (name, typ, pins) in enumerate(flops):
        p = "RESET_B" if "RESET_B" in pins else "SET_B" if "SET_B" in pins else None
        if p is None:
            continue
        starts, _ = cone(pins[p])
        srcs = {("flop:" + dom[s[1]]) if s[0] == "flop" else s[1] for s in starts}
        if srcs <= {"flop:" + dom[i], "rst_n"} and srcs:
            reset_ok += 1
        else:
            reset_bad.append((name_of(i), dom[i], sorted(srcs)))

    lines = ["Clock domain crossings and resets, %s" % os.path.basename(run.rstrip("/")), "",
             "flip-flops by clock domain: " + ", ".join("%s %d" % kv for kv in sorted(counts.items())), ""]
    by_pair = {}
    for pair, reg in sync:
        by_pair[pair] = by_pair.get(pair, 0) + 1
    lines.append("two-flip-flop synchronizers (first stages): %d" % len(sync))
    for pair, c in sorted(by_pair.items()):
        lines.append("  %-12s %4d" % (pair, c))
    for kind in (FIFO, CONFIG):
        rows = sorted((k, v) for k, v in stable.items() if k[0] == kind)
        lines += ["", "%s read in another domain: %d registers" % (kind, len(rows)),
                  "  %-12s %-28s %5s %6s   %s" % ("domains", "register", "bits", "loads", "read by")]
        for (why, pair, src), (bits, ends) in rows:
            names = sorted({re.sub(r"\[\d+\]", "[*]", e) for e in ends})
            lines.append("  %-12s %-28s %5d %6d   %s" % (pair, src, len(bits), len(ends),
                                                        " ".join(names[:4]) + (" ..." if len(names) > 4 else "")))
    lines += ["", "resets: %d flip-flops reset from the synchronizer of their own domain, %d not" % (reset_ok, len(reset_bad))]
    for reg, dm, srcs in reset_bad[:20]:
        lines.append("  %-40s %-6s %s" % (reg, dm, " ".join(srcs)))
    lines += ["", "crossings that fail the check: %d" % len(bad)]
    for pair, reg, why in bad[:60]:
        lines.append("  %-12s %-40s %s" % (pair, reg, why))
    ok = not bad and not reset_bad
    lines += ["", "RESULT: %s (CDC structure)" % ("PASS" if ok else "FAIL")]
    report = "\n".join(lines)
    print(report)
    out = opt["--out"] or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "tb", "out", "cdc_check.txt")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, "w").write(report + "\n")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
