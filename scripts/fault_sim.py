"""Scan test patterns for the placed-and-routed netlist, with the stuck-at fault coverage they
reach measured by fault simulation.

  python3 scripts/fault_sim.py flow/runs/<tag> [prefix] [--lib <liberty file>] [--seed N]
                               [--batches N] [--backtracks N] [--no-atpg 1]
                               [--check N] [--fault-checks N]

Patterns come from two sources. First random ones, in batches of 1024, until a batch adds
almost nothing (--batches is the upper limit). Then, for every fault still undetected, a
search for one pattern that detects it (PODEM, see below in the code); what the search leaves
open in a pattern is filled at random 64 times, and all of it is fault simulated again.

Reads <run>/final/nl/eth_mac_top.nl.v and <run>/*-eth-scaninsert/scan_chains.json; the cell
functions come from the liberty file of the standard cells (default: the one in /pdk, so run
it inside the container). Writes

  tb/vec/<prefix>_pat.txt.gz    the patterns that detect something (format below)
  tb/vec/<prefix>_pat_chk.txt   the first few of them plus a few fault checks, for
                                tb/tb_scan_pat3.v (gate-level simulation)
  tb/vec/<prefix>_pat_faults.v  the faults of those checks as force statements
  tb/out/<prefix>_faults.json   the numbers
  tb/out/<prefix>_faults.txt    the report

The test, as a tester would run it
  chain test    reset values and a flush pattern through every chain (tb/tb_scan3.v)
  reset pattern load the chains, pulse rst_n, unload: every flip-flop with a reset shows its
                reset value
  capture       load the chains, apply the data inputs, compare the outputs, pulse the clock
                of ONE domain, unload. Only one domain captures per pattern, so no result
                depends on the skew between two clock trees.

The fault model is single stuck-at-0/1 on every cell pin: one pair of faults on every net
(stem), and one pair on every input pin of a net that drives more than one pin (branch).
Values are three-valued (0, 1, unknown): the memories and the flip-flops outside the chains
are unknown, and a fault counts as detected only where the good and the faulty value are
both known and differ. Simulation is pattern-parallel (one bit per pattern in a Python
integer), one fault at a time, event-driven from the fault site.

How a fault counts as detected
  capture   a data input of a flip-flop of the capturing domain, or an output pin, differs
  reset     after the reset pulse a flip-flop holds a value it should not
  chain     the fault changes what the chains shift, the clock at a flip-flop, or holds a
            reset active: the chain test fails (counted by implication, as test tools do;
            the chain test itself is simulated at gate level by tb/tb_scan3.v)

Pattern file: one pattern per line,
  <C|R> <domain> <data inputs> <expected outputs> <load 0> <load 1> <load 2> <unload 0> <unload 1> <unload 2>
every field a binary number whose rightmost bit is the first one shifted in or out (for the
pins: the last name of the list in the header line); x is "do not compare".
"""
import glob
import gzip
import heapq
import json
import os
import random
import re
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOP = "eth_mac_top"
CLOCKS = ["clk", "gmii_tx_clk", "gmii_rx_clk"]          # capture clock of chain 0, 1, 2
HELD = {"clk125": 0, "test_mode": 1}                     # pins with a fixed value in the test
CONTROL = set(CLOCKS) | set(HELD) | {"rst_n", "scan_en"}
# pin order of the pattern file and of tb/tb_scan_pat3.v
DATA_IN = ("gmii_col gmii_crs gmii_rx_dv gmii_rx_er m_axis_tready mdio_i penable psel pwrite s_axis_tlast "
           "s_axis_tvalid gmii_rxd:8 paddr:8 pwdata:8 s_axis_tdata:32 s_axis_tkeep:4 s_axis_tuser:3")
DATA_OUT = ("gmii_gtx_clk gmii_tx_en gmii_tx_er irq m_axis_tlast m_axis_tvalid mdc mdio_o mdio_oe pps pready "
            "s_axis_tready gmii_txd:8 m_axis_tdata:32 m_axis_tkeep:4 m_axis_tuser:8 prdata:8")


def expand(spec):
    out = []
    for t in spec.split():
        name, _, width = t.partition(":")
        out += ["%s[%d]" % (name, i) for i in range(int(width) - 1, -1, -1)] if width else [name]
    return out


SLOTS = 16          # deterministic patterns per batch, each filled W / SLOTS times at random
SKIP_CELL = re.compile(r"sky130_fd_sc_hd__(decap|fill|tapvpwrvgnd|diode)|sky130_ef_sc_hd__decap")


# ---------------------------------------------------------------- liberty: cell functions
def liberty_cells(path, wanted):
    """{cell: {"in": [pins], "out": {pin: function}}} for the cells named in `wanted`."""
    text = open(path).read()
    cells = {}
    for name in wanted:
        at = text.find('cell ("%s")' % name)
        if at < 0:
            raise SystemExit("cell %s not in %s" % (name, path))
        depth, i = 0, text.index("{", at)
        j = i
        while True:
            a, b = text.find("{", j + 1), text.find("}", j + 1)
            if depth == 0 and (a < 0 or b < a):
                break
            if a >= 0 and a < b:
                depth, j = depth + 1, a
            else:
                depth, j = depth - 1, b
        body = text[i:b]
        ins, outs = [], {}
        for m in re.finditer(r'\bpin\s*\(\s*"?(\w+)"?\s*\)\s*\{', body):
            end = body.find("\n        }", m.end())
            pin = body[m.end():end if end > 0 else len(body)]
            d = re.search(r'direction\s*:\s*"?(\w+)"?', pin)
            if d and d.group(1) == "input":
                if m.group(1) not in ins:
                    ins.append(m.group(1))
            elif d and d.group(1) == "output":
                f = re.search(r'function\s*:\s*"([^"]*)"', pin)
                outs[m.group(1)] = f.group(1) if f else None
        cells[name] = {"in": ins, "out": outs}
    return cells


def parse_function(s):
    """Liberty boolean expression -> nested tuples. Precedence: ! , ^ , & , | ."""
    tok = re.findall(r"\w+|[!&|^()'*+]", s)
    pos = [0]

    def peek():
        return tok[pos[0]] if pos[0] < len(tok) else None

    def take():
        pos[0] += 1
        return tok[pos[0] - 1]

    def atom():
        t = take()
        if t == "!":
            return ("not", atom())
        if t == "(":
            e = expr()
            assert take() == ")"
        elif t in ("0", "1"):
            e = ("const", int(t))
        else:
            e = ("var", t)
        while peek() == "'":
            take()
            e = ("not", e)
        return e

    def xor():
        e = atom()
        while peek() == "^":
            take()
            e = ("xor", e, atom())
        return e

    def conj():
        e = xor()
        while peek() in ("&", "*") or (peek() is not None and peek() not in ("|", "+", ")")):
            if peek() in ("&", "*"):
                take()
            e = ("and", e, xor())
        return e

    def expr():
        e = conj()
        while peek() in ("|", "+"):
            take()
            e = ("or", e, conj())
        return e

    e = expr()
    assert pos[0] == len(tok), s
    return e


def compile_function(ast, pins, env):
    """Python function (Ah, Al, Bh, Bl, ...) -> (h, l): h has a bit where the value is 1, l where 0."""
    lines, n = [], [0]

    def gen(a):
        if a[0] == "var":
            return a[1] + "_h", a[1] + "_l"
        if a[0] == "const":
            return ("M", "0") if a[1] else ("0", "M")
        if a[0] == "not":
            h, l = gen(a[1])
            return l, h
        xh, xl = gen(a[1])
        yh, yl = gen(a[2])
        if a[0] == "and":
            return "(%s&%s)" % (xh, yh), "(%s|%s)" % (xl, yl)
        if a[0] == "or":
            return "(%s|%s)" % (xh, yh), "(%s&%s)" % (xl, yl)
        n[0] += 1
        t = "t%d" % n[0]
        lines.append("    %sxh=%s; %sxl=%s; %syh=%s; %syl=%s" % (t, xh, t, xl, t, yh, t, yl))
        return "(%sxh&%syl|%sxl&%syh)" % (t, t, t, t), "(%sxh&%syh|%sxl&%syl)" % (t, t, t, t)

    h, l = gen(ast)
    src = "def f(%s):\n%s\n    return %s, %s\n" % (
        ", ".join("%s_h, %s_l" % (p, p) for p in pins), "\n".join(lines), h, l)
    scope = {}
    exec(src, env, scope)
    return scope["f"]


# ---------------------------------------------------------------- netlist
def clean(name):
    name = name.strip()
    return name[1:].strip() if name.startswith("\\") else name


def read_netlist(path):
    text = re.sub(r"//.*", "", open(path).read())
    text = text[text.index("module " + TOP):]
    ports = {}
    for m in re.finditer(r"^\s*(input|output)\s+(?:\[(\d+):(\d+)\]\s*)?([^;]+);", text, re.M):
        bits = [clean(m.group(4))] if m.group(2) is None else [
            "%s[%d]" % (clean(m.group(4)), i) for i in range(int(m.group(2)), int(m.group(3)) - 1, -1)]
        for b in bits:
            ports[b] = m.group(1)
    insts = []
    for m in re.finditer(r"^\s*(sky130_\w+)\s+(\\\S+\s|\w+)\s*\((.*?)\)\s*;", text, re.M | re.S):
        if SKIP_CELL.match(m.group(1)):
            continue
        pins = {}
        for p in re.finditer(r"\.(\w+)\s*\(\s*([^()]*?)\s*\)", m.group(3), re.S):
            v = p.group(2).strip()
            if v.startswith("{"):
                v = [clean(x) for x in v[1:-1].split(",")]
            pins[p.group(1)] = clean(v) if isinstance(v, str) else v
        insts.append((m.group(1), clean(m.group(2)), pins))
    assigns = [(clean(a), clean(b)) for a, b in re.findall(r"^\s*assign\s+(.+?)\s*=\s*(.+?)\s*;", text, re.M)]
    return ports, insts, assigns


class Design:
    def __init__(self, run, lib):
        ports, insts, assigns = read_netlist(os.path.join(run, "final", "nl", TOP + ".nl.v"))
        chains = json.load(open(glob.glob(os.path.join(run, "*-eth-scaninsert", "scan_chains.json"))[0]))
        self.chains = chains["chains"]
        self.ports = ports
        self.env = {"M": 0}
        lib = liberty_cells(lib, sorted({t for t, _, _ in insts if t.startswith("sky130_fd_sc_hd__")}))
        fns = {}

        self.net_id, self.net_name = {}, []
        self.g_fn, self.g_in, self.g_out, self.g_name, self.g_pins = [], [], [], [], []
        self.driver = {}

        def net(name):
            if name not in self.net_id:
                self.net_id[name] = len(self.net_name)
                self.net_name.append(name)
            return self.net_id[name]

        def gate(fn, ins, out, name, pins):
            self.driver[out] = len(self.g_fn)
            self.g_fn.append(fn); self.g_in.append(tuple(ins)); self.g_out.append(out)
            self.g_name.append(name); self.g_pins.append(pins)

        buf = compile_function(("var", "A"), ["A"], self.env)
        mux = compile_function(parse_function("(D&!SCE)|(SCD&SCE)"), ["D", "SCD", "SCE"], self.env)
        clr = compile_function(parse_function("Q&R"), ["R", "Q"], self.env)
        pre = compile_function(parse_function("Q|!S"), ["S", "Q"], self.env)

        where = {f["name"]: (k, i) for k, c in enumerate(self.chains) for i, f in enumerate(c["order"])}
        self.flops = []          # scan flip-flops: dict(name, chain, pos, q, ns, pr, reset)
        self.unknown = []        # nets without a known value: memory outputs, flip-flops outside the chains
        self.dead_ends = {"memory pins": set(), "flip-flops outside the chains": set()}
        self.sinks_unobserved = 0
        for typ, name, pins in insts:
            if typ.startswith("sky130_sram"):
                for p, v in pins.items():
                    if p.startswith("dout"):
                        self.unknown += [net(x) for x in v]
                    else:
                        for x in (v if isinstance(v, list) else [v]):
                            self.dead_ends["memory pins"].add(net(x))
                continue
            cell = lib[typ]
            if "CLK" in cell["in"]:
                q = net(pins["Q"])
                if name not in where:
                    self.unknown.append(q)
                    for p in cell["in"]:
                        self.dead_ends["flip-flops outside the chains"].add(net(pins[p]))
                    continue
                k, i = where[name]
                f = {"name": name, "chain": k, "pos": i, "q": q, "reset": self.chains[k]["order"][i]["reset"],
                     "reg": self.chains[k]["order"][i]["q"]}
                f["ns"] = net("ns:" + name)
                gate(mux, [net(pins["D"]), net(pins["SCD"]), net(pins["SCE"])], f["ns"], name, ["D", "SCD", "SCE"])
                f["ck"] = net("ck:" + name)
                gate(buf, [net(pins["CLK"])], f["ck"], name, ["CLK"])
                if "RESET_B" in pins or "SET_B" in pins:
                    p = "RESET_B" if "RESET_B" in pins else "SET_B"
                    f["pr"] = net("pr:" + name)
                    gate(clr if p == "RESET_B" else pre, [net(pins[p]), q], f["pr"], name, [p, "Q(state)"])
                self.flops.append(f)
                continue
            for out, fn in cell["out"].items():
                if out not in pins or pins[out] == "":
                    continue
                key = (typ, out)
                if key not in fns:
                    fns[key] = compile_function(parse_function(fn), cell["in"], self.env)
                gate(fns[key], [net(pins[p]) for p in cell["in"]], net(pins[out]), name, cell["in"])
        for a, b in assigns:
            gate(buf, [net(b)], net(a), "assign", ["A"])

        self.pi = [p for p, d in ports.items() if d == "input"]
        self.po = [p for p, d in ports.items() if d == "output"]
        self.data_in = expand(DATA_IN)
        if set(self.data_in) != {p for p in self.pi if p not in CONTROL} or set(expand(DATA_OUT)) != set(self.po):
            raise SystemExit("the pins of the netlist are not the ones of DATA_IN and DATA_OUT")
        self.po = expand(DATA_OUT)
        n = len(self.net_name)
        self.fanout = [[] for _ in range(n)]            # (gate, input index)
        for g, ins in enumerate(self.g_in):
            for k, x in enumerate(ins):
                self.fanout[x].append((g, k))
        # levels
        level = [0] * n
        indeg = [len(set(ins)) for ins in self.g_in]
        ready = [x for x in range(n) if x not in self.driver]
        order = [g for g, k in enumerate(indeg) if k == 0]        # tie cells
        ready += [self.g_out[g] for g in order]
        seen = set()
        while ready:
            x = ready.pop()
            for g, _ in self.fanout[x]:
                if (g, x) in seen:
                    continue
                seen.add((g, x))
                indeg[g] -= 1
                level[self.g_out[g]] = max(level[self.g_out[g]], level[x] + 1)
                if indeg[g] == 0:
                    order.append(g)
                    ready.append(self.g_out[g])
        if len(order) != len(self.g_fn):
            raise SystemExit("combinational loop: %d gates not ordered" % (len(self.g_fn) - len(order)))
        self.order = sorted(order, key=lambda g: level[self.g_out[g]])
        self.g_level = [level[o] for o in self.g_out]

    def simulate(self, H, L):
        fn, gi, go = self.g_fn, self.g_in, self.g_out
        for g in self.order:
            ins = gi[g]
            k = len(ins)
            if k == 1:
                a, = ins
                H[go[g]], L[go[g]] = fn[g](H[a], L[a])
            elif k == 2:
                a, b = ins
                H[go[g]], L[go[g]] = fn[g](H[a], L[a], H[b], L[b])
            elif k == 3:
                a, b, c = ins
                H[go[g]], L[go[g]] = fn[g](H[a], L[a], H[b], L[b], H[c], L[c])
            else:
                args = []
                for x in ins:
                    args.append(H[x]); args.append(L[x])
                H[go[g]], L[go[g]] = fn[g](*args)


def biased(rng, width, weight):
    """Random integer whose bits are 1 with probability weight/8."""
    r = [rng.getrandbits(width) for _ in range(3)]
    return {1: r[0] & r[1] & r[2], 2: r[0] & r[1], 3: r[0] & (r[1] | r[2]), 4: r[0],
            5: r[0] | (r[1] & r[2]), 6: r[0] | r[1], 7: r[0] | r[1] | r[2]}[weight]


def main():
    args = sys.argv[1:]
    opt = {"--lib": None, "--seed": "1", "--batches": "6", "--check": "9", "--width": "1024",
           "--no-atpg": "0", "--backtracks": "100", "--fault-checks": "5"}
    pos = []
    while args:
        a = args.pop(0)
        if a in opt:
            opt[a] = args.pop(0)
        else:
            pos.append(a)
    run = pos[0]
    prefix = pos[1] if len(pos) > 1 else "scan3"
    lib = opt["--lib"] or glob.glob("/pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib")[0]
    W = int(opt["--width"])
    M = (1 << W) - 1
    rng = random.Random(int(opt["--seed"]))
    t0 = time.time()
    d = Design(run, lib)
    d.env["M"] = M
    n = len(d.net_name)
    nid = d.net_id
    print("%d gates, %d nets, %d scan flip-flops in %d chains, %d nets unknown (memories, flip-flops outside the chains)"
          % (len(d.g_fn) - sum(2 + ("pr" in f) for f in d.flops), n, len(d.flops), len(d.chains), len(d.unknown)))

    # ---- fault list
    po_nets = {nid[p] for p in d.po if p in nid}
    faults = []                        # (net, gate or -1, input index, stuck value)
    unused = 0
    for x in range(n):
        name = d.net_name[x]
        if name[:3] in ("ns:", "ck:", "pr:"):
            continue
        sinks = [(g, k) for g, k in d.fanout[x] if not (d.g_pins[g][k] == "Q(state)")]
        loads = len(sinks) + (x in po_nets)
        if loads == 0 and x not in d.unknown and x in d.driver or (loads == 0 and name in d.ports):
            unused += 2
            continue
        if x in d.driver or name in d.ports:
            faults.append((x, -1, 0, 0)); faults.append((x, -1, 0, 1))
        if loads > 1:
            for g, k in sinks:
                faults.append((x, g, k, 0)); faults.append((x, g, k, 1))
    total = len(faults)
    print("%d faults (%d more on outputs that drive nothing are left out)" % (total, unused))

    alive = list(range(total))
    found = {}                         # fault -> class
    seen0 = [0] * n
    seen1 = [0] * n
    patterns = []                      # kept patterns
    by_fault_pattern = {}              # fault -> (pattern index in `patterns`) for capture detections

    FH = [0] * n
    FL = [0] * n
    fn, gi, go, glev, fanout = d.g_fn, d.g_in, d.g_out, d.g_level, d.fanout
    made = {"random": 0, "deterministic": 0}

    def batch(kind, number, slots=None):
        """One batch of W patterns. slots: deterministic patterns, each a (values of some
        inputs and flip-flops, capturing domain); every slot fills W / SLOTS patterns, the
        rest of each pattern is random."""
        nonlocal alive
        H = [0] * n
        L = [0] * n
        weighted = kind == "C" and number % 2 == 1 and slots is None
        for f in d.flops:
            r = biased(rng, W, rng.choice((1, 2, 4, 4, 6, 7))) if weighted else rng.getrandbits(W)
            H[f["q"]], L[f["q"]] = r, ~r & M
        for p in d.pi:
            if p not in nid:
                continue
            if p in HELD:
                r = M if HELD[p] else 0
            elif p == "rst_n":
                r = 0 if kind == "R" else M
            elif p == "scan_en":
                r = 0 if kind == "C" else M
            elif p in CLOCKS:
                r = rng.getrandbits(W) if kind == "S" else 0
            else:
                r = biased(rng, W, rng.choice((1, 2, 4, 4, 6, 7))) if weighted else rng.getrandbits(W)
            H[nid[p]], L[nid[p]] = r, ~r & M
        if kind == "S":
            H[nid["clk125"]] = rng.getrandbits(W)
            L[nid["clk125"]] = ~H[nid["clk125"]] & M
        dom = [0] * len(d.chains)
        if slots is not None:
            span = (1 << (W // SLOTS)) - 1
            for j, (cube, k) in enumerate(slots):
                m = span << (j * (W // SLOTS))
                dom[k] |= m
                for x, v in cube.items():
                    H[x], L[x] = (H[x] | m, L[x] & ~m) if v else (H[x] & ~m, L[x] | m)
        d.simulate(H, L)
        for x in range(n):
            if H[x]: seen1[x] = 1
            if L[x]: seen0[x] = 1
        # which patterns capture which domain: the chains share the batch in proportion to their size
        if kind == "C" and slots is None:
            sizes = [c["length"] for c in d.chains]
            edge, acc = [0], 0
            for s in sizes:
                acc += s
                edge.append(max(edge[-1] + 8, min(W, round(W * acc / sum(sizes)))))
            edge[-1] = W
            for k in range(len(sizes)):
                dom[k] = ((1 << edge[k + 1]) - 1) & ~((1 << edge[k]) - 1)
        obs = [0] * n
        cls = [None] * n
        for f in d.flops:
            if kind == "S":
                obs[f["ns"]], cls[f["ns"]] = M, "chain"
            elif kind == "C":
                obs[f["ns"]], cls[f["ns"]] = dom[f["chain"]], "capture"
            obs[f["ck"]], cls[f["ck"]] = M, "chain"
            if "pr" in f:
                obs[f["pr"]], cls[f["pr"]] = M, ("reset" if kind == "R" else "chain")
        if kind == "C":
            for x in po_nets:
                obs[x], cls[x] = M, "capture"

        FH[:] = H
        FL[:] = L
        chosen = 0
        credit = {}
        still = []
        for fi in alive:
            x, g0, k0, v = faults[fi]
            act = H[x] if v == 0 else L[x]              # patterns in which the fault changes the net
            if not act:
                still.append(fi)
                continue
            touched = []
            heap = []
            queued = set()
            det = 0
            where = None
            if g0 < 0:
                FH[x], FL[x] = (H[x] & ~act, L[x] | act) if v == 0 else (H[x] | act, L[x] & ~act)
                touched.append(x)
                if obs[x]:
                    det, where = act & obs[x], x
                for g, _ in fanout[x]:
                    if g not in queued:
                        queued.add(g); heapq.heappush(heap, (glev[g], g))
            else:
                a = []
                for k, y in enumerate(gi[g0]):
                    if k == k0:
                        a.append(H[y] & ~act if v == 0 else H[y] | act)
                        a.append(L[y] | act if v == 0 else L[y] & ~act)
                    else:
                        a.append(H[y]); a.append(L[y])
                oh, ol = fn[g0](*a)
                o = go[g0]
                if oh != H[o] or ol != L[o]:
                    FH[o], FL[o] = oh, ol
                    touched.append(o)
                    if obs[o]:
                        det, where = ((H[o] & ol) | (L[o] & oh)) & obs[o], o
                    for g, _ in fanout[o]:
                        if g not in queued:
                            queued.add(g); heapq.heappush(heap, (glev[g], g))
            while heap and not det:
                _, g = heapq.heappop(heap)
                a = []
                for y in gi[g]:
                    a.append(FH[y]); a.append(FL[y])
                oh, ol = fn[g](*a)
                o = go[g]
                if oh == H[o] and ol == L[o]:
                    continue
                FH[o], FL[o] = oh, ol
                touched.append(o)
                if obs[o]:
                    det = ((H[o] & ol) | (L[o] & oh)) & obs[o]
                    where = o
                    if det:
                        break
                for g2, _ in fanout[o]:
                    if g2 not in queued:
                        queued.add(g2); heapq.heappush(heap, (glev[g2], g2))
            for y in touched:
                FH[y], FL[y] = H[y], L[y]
            if det:
                found[fi] = cls[where]
                if kind != "S":
                    if not det & chosen:
                        chosen |= det & -det
                    bit = (det & chosen)
                    bit &= -bit
                    credit[fi] = bit.bit_length() - 1
            else:
                still.append(fi)
        alive = still
        # keep the patterns that detected something
        if kind != "S" and chosen:
            index = {}
            bits = [b for b in range(W) if chosen >> b & 1]
            for b in bits:
                def val(x):
                    return "1" if H[x] >> b & 1 else "0" if L[x] >> b & 1 else "x"
                k = next((i for i in range(len(d.chains)) if dom[i] >> b & 1), 0)
                made["deterministic" if slots is not None else "random"] += 1
                load = [[None] * c["length"] for c in d.chains]
                unload = [[None] * c["length"] for c in d.chains]
                for f in d.flops:
                    load[f["chain"]][f["pos"]] = val(f["q"])
                    if kind == "R":
                        u = val(f["pr"]) if "pr" in f else val(f["q"])
                    else:
                        u = val(f["ns"]) if f["chain"] == k else val(f["q"])
                    unload[f["chain"]][f["pos"]] = u
                index[b] = len(patterns)
                patterns.append({
                    "kind": kind, "domain": k,
                    "in": "".join(val(nid[p]) if p in nid else "0" for p in d.data_in),
                    "out": "".join((val(nid[p]) if p in nid else "x") if kind == "C" else "x" for p in d.po),
                    # position 0 of a chain is next to the scan input: it holds the last bit shifted in
                    "load": ["".join(c) for c in load], "unload": ["".join(c) for c in unload]})
            for fi, b in credit.items():
                by_fault_pattern[fi] = index[b]
        return len(still)

    left = batch("S", 0)
    print("chain test (by implication): %d detected, %d left   [%.0f s]" % (total - left, left, time.time() - t0))
    for i in range(2):
        left = batch("R", i)
    print("reset patterns: %d left, %d patterns kept   [%.0f s]" % (left, len(patterns), time.time() - t0))
    quiet = 0
    for i in range(int(opt["--batches"])):
        before = left
        left = batch("C", i)
        print("capture batch %2d (%s): %6d left, %5d patterns kept   [%.0f s]"
              % (i + 1, "weighted" if i % 2 else "uniform ", left, len(patterns), time.time() - t0), flush=True)
        quiet = quiet + 1 if before - left < total * 0.0002 else 0
        if quiet >= 4:
            break

    # ---- deterministic patterns (PODEM) for the faults that random patterns did not reach
    # One pattern is searched for one fault: values are given to flip-flops and inputs one at
    # a time, each chosen by tracing back from what is needed next (first the opposite of the
    # stuck value at the fault, then free side inputs along a path to a flip-flop or output),
    # and implied forward in the good and in the faulty circuit. A choice that cannot work is
    # reversed. If every choice has been reversed, no pattern exists under the conditions of
    # the test: the fault is untestable. The search gives up after LIMIT reversals.
    untestable, aborted = set(), set()
    if not int(opt["--no-atpg"]):
        d.env["M"] = 1
        GH = [0] * n
        GL = [0] * n
        for p in d.pi:
            if p in nid and p in CONTROL:
                one = HELD.get(p, 1 if p == "rst_n" else 0)
                GH[nid[p]], GL[nid[p]] = one, 1 - one
        d.simulate(GH, GL)
        PH, PL = GH[:], GL[:]                       # faulty circuit
        assignable = [False] * n
        for f in d.flops:
            assignable[f["q"]] = True
        for p in d.data_in:
            if p in nid:
                assignable[nid[p]] = True
        controllable = assignable[:]
        for g in d.order:
            if any(controllable[y] for y in gi[g]):
                controllable[go[g]] = True
        observed = {}
        for f in d.flops:
            observed[f["ns"]] = f["chain"]
        for y in po_nets:
            observed[y] = 0
        driver = d.driver
        LIMIT = int(opt["--backtracks"])

        def podem(fi):
            x, g0, k0, v = faults[fi]
            undo, stack = [], []

            def put(y, a, b, c, e):
                undo.append((y, GH[y], GL[y], PH[y], PL[y]))
                GH[y], GL[y], PH[y], PL[y] = a, b, c, e

            def restore(mark):
                while len(undo) > mark:
                    y, a, b, c, e = undo.pop()
                    GH[y], GL[y], PH[y], PL[y] = a, b, c, e

            def evaluate(g, force=None, val=0):
                a, b = [], []
                for k, y in enumerate(gi[g]):
                    if y == force:
                        a.append(val); a.append(1 - val)
                    else:
                        a.append(GH[y]); a.append(GL[y])
                    if (g == g0 and k == k0) or (g0 < 0 and y == x):
                        b.append(v); b.append(1 - v)
                    elif y == force:
                        b.append(val); b.append(1 - val)
                    else:
                        b.append(PH[y]); b.append(PL[y])
                oh, ol = fn[g](*a)
                fh, fl = (oh, ol) if a == b else fn[g](*b)
                if g0 < 0 and go[g] == x:
                    fh, fl = v, 1 - v
                return oh, ol, fh, fl

            def imply(gates):
                heap = [(glev[g], g) for g in gates]
                heapq.heapify(heap)
                queued = set(gates)
                while heap:
                    _, g = heapq.heappop(heap)
                    r = evaluate(g)
                    o = go[g]
                    if r != (GH[o], GL[o], PH[o], PL[o]):
                        put(o, *r)
                        for g2, _ in fanout[o]:
                            if g2 not in queued:
                                queued.add(g2); heapq.heappush(heap, (glev[g2], g2))

            def assign(y, val):
                if g0 < 0 and y == x:
                    put(y, val, 1 - val, v, 1 - v)
                else:
                    put(y, val, 1 - val, val, 1 - val)
                imply({g for g, _ in fanout[y]})

            def backtrace(y, b):
                while not assignable[y]:
                    g = driver.get(y)
                    if g is None:
                        return None
                    best = None
                    for z in gi[g]:
                        if GH[z] | GL[z] or not controllable[z]:
                            continue
                        for c in (0, 1):
                            oh, ol, _, _ = evaluate(g, z, c)
                            if (oh if b else ol):
                                best = (z, c)
                                break
                            if not (oh | ol) and best is None:
                                best = (z, c)
                        else:
                            continue
                        break
                    if best is None:
                        return None
                    y, b = best
                return y, b

            def analyze():
                """("detected", net) / ("conflict", None) / ("objective", (net, value))"""
                if (GH[x] if v else GL[x]):
                    return "conflict", None                 # the net sits at the stuck value
                if not (GH[x] | GL[x]):
                    return ("objective", (x, 1 - v)) if controllable[x] else ("conflict", None)
                frontier, walk = [], []
                if g0 < 0:
                    walk.append(x)
                else:
                    o = go[g0]
                    oh, ol, fh, fl = GH[o], GL[o], PH[o], PL[o]
                    if (oh & fl) | (ol & fh):
                        walk.append(o)
                    elif not (oh | ol) or not (fh | fl):
                        frontier.append(g0)
                seen = set(walk)
                while walk:
                    y = walk.pop()
                    if y in observed:
                        return "detected", y
                    for g, _ in fanout[y]:
                        o = go[g]
                        if o in seen:
                            continue
                        oh, ol, fh, fl = GH[o], GL[o], PH[o], PL[o]
                        if (oh & fl) | (ol & fh):
                            seen.add(o); walk.append(o)
                        elif not (oh | ol) or not (fh | fl):
                            frontier.append(g)
                keep = None
                for g in sorted(set(frontier), key=lambda g: -glev[g]):
                    for z in gi[g]:
                        if GH[z] | GL[z] or not controllable[z]:
                            continue
                        for c in (0, 1):
                            oh, ol, fh, fl = evaluate(g, z, c)
                            if (oh & fl) | (ol & fh):
                                return "objective", (z, c)
                            if (not (oh | ol) or not (fh | fl)) and keep is None:
                                keep = (z, c)
                return ("objective", keep) if keep else ("conflict", None)

            if g0 < 0:
                put(x, GH[x], GL[x], v, 1 - v)
                imply({g for g, _ in fanout[x]})
            else:
                imply({g0})
            reversals = 0
            while True:
                status, what = analyze()
                if status == "detected":
                    cube = {y: val for y, val, _, _ in stack}
                    restore(0)
                    return cube, observed[what]
                if status == "objective":
                    target = backtrace(*what)
                    if target is not None:
                        stack.append([target[0], target[1], False, len(undo)])
                        assign(*target)
                        continue
                while stack and stack[-1][2]:
                    restore(stack.pop()[3])
                if not stack:
                    restore(0)
                    return None, None
                reversals += 1
                if reversals > LIMIT:
                    restore(0)
                    return "abort", None
                top = stack[-1]
                restore(top[3])
                top[1], top[2] = 1 - top[1], True
                assign(top[0], top[1])

        tried = set()
        rounds = 0
        while True:
            slots, targets = [], []
            for fi in alive:
                if fi in tried:
                    continue
                tried.add(fi)
                cube, k = podem(fi)
                if cube is None:
                    untestable.add(fi)
                elif cube == "abort":
                    aborted.add(fi)
                else:
                    slots.append((cube, k)); targets.append(fi)
                    if len(slots) == SLOTS:
                        break
            if not slots:
                break
            d.env["M"] = M
            left = batch("C", 0, slots)
            d.env["M"] = 1
            rounds += 1
            missed = sum(fi not in found for fi in targets)
            if rounds % 10 == 0 or missed:
                print("deterministic round %3d: %6d left, %5d patterns kept, %d untestable, %d given up%s   [%.0f s]"
                      % (rounds, left, len(patterns), len(untestable), len(aborted),
                         ", %d TARGETS MISSED" % missed if missed else "", time.time() - t0), flush=True)
        d.env["M"] = M
        print("deterministic patterns: %d rounds, %d left, %d patterns kept   [%.0f s]"
              % (rounds, len(alive), len(patterns), time.time() - t0))

    # ---- report
    by_class = {}
    for c in found.values():
        by_class[c] = by_class.get(c, 0) + 1
    # where the faults that are left sit: the register (or output pin) that the logic behind
    # the fault leads to first
    reg_of = {f["ns"]: f["reg"] for f in d.flops}
    sink_of = {}
    for typ_pin, names in d.dead_ends.items():
        for y in names:
            sink_of[y] = typ_pin

    def block_of(fi):
        x, g0, k0, v = faults[fi]
        walk, seen = [x if g0 < 0 else go[g0]], set()
        while walk:
            y = walk.pop(0)
            if y in seen or len(seen) > 400:
                continue
            seen.add(y)
            if y in reg_of:
                name = re.sub(r"\[\d+\]", "", reg_of[y])
                return name.split(".")[0] if "." in name else name
            if y in po_nets:
                return "output pins"
            if y in sink_of and not fanout[y]:
                return sink_of[y]
            walk += [go[g] for g, _ in fanout[y]]
        return "other"

    groups = {}
    for fi in alive:
        kind = "no pattern exists" if fi in untestable else "search given up" if fi in aborted else "not tried"
        key = (block_of(fi), kind)
        groups[key] = groups.get(key, 0) + 1
    det = total - len(alive)
    n_unt = len(untestable & set(alive))
    n_abo = len(alive) - n_unt
    res = {
        "faults": total, "detected": det, "by_class": by_class,
        "undetected_untestable": n_unt, "undetected_given_up": n_abo,
        "fault_coverage_pct": round(100.0 * det / total, 2),
        "test_coverage_pct": round(100.0 * det / (total - n_unt), 2),
        "patterns": len(patterns),
        "patterns_reset": sum(p["kind"] == "R" for p in patterns),
        "patterns_capture": sum(p["kind"] == "C" for p in patterns),
        "patterns_from_random": made["random"], "patterns_from_search": made["deterministic"],
        "scan_flops": len(d.flops), "chains": [c["length"] for c in d.chains],
        "left_out_unused_outputs": unused, "seed": int(opt["--seed"]), "width": W,
        "backtrack_limit": int(opt["--backtracks"]),
    }
    lines = [
        "Stuck-at fault simulation of the scan test, %s" % os.path.basename(run.rstrip("/")),
        "",
        "faults (stuck-at-0/1 on stems and branches)        %7d" % total,
        "detected                                           %7d   %.2f %%" % (det, res["fault_coverage_pct"]),
        "  by the chain test (implied)                      %7d" % by_class.get("chain", 0),
        "  by the reset patterns                            %7d" % by_class.get("reset", 0),
        "  by the capture patterns                          %7d" % by_class.get("capture", 0),
        "not detected                                       %7d" % len(alive),
        "  no pattern exists under the test conditions      %7d   (search exhausted: held by test_mode, scan_en," % n_unt,
        "                                                             tie cells, memories, flip-flops outside the chains)",
        "  search given up after %4d reversals             %7d" % (res["backtrack_limit"], n_abo),
        "coverage without the faults that have no pattern   %.2f %%" % res["test_coverage_pct"],
        "",
        "patterns: %d reset, %d capture (%d kept from random batches, %d from the search for single faults)"
        % (res["patterns_reset"], res["patterns_capture"], made["random"] - res["patterns_reset"], made["deterministic"]),
        "",
        "not detected, by the register or pin behind the fault:",
    ]
    for (blk, kind), c in sorted(groups.items(), key=lambda kv: -kv[1])[:30]:
        lines.append("  %-30s %-20s %6d" % (blk, kind, c))
    rest = sum(c for _, c in sorted(groups.items(), key=lambda kv: -kv[1])[30:])
    if rest:
        lines.append("  %-30s %-20s %6d" % ("(the rest)", "", rest))
    report = "\n".join(lines)
    print("\n" + report)
    os.makedirs(os.path.join(ROOT, "tb", "out"), exist_ok=True)
    open(os.path.join(ROOT, "tb", "out", prefix + "_faults.txt"), "w").write(report + "\n")
    json.dump(res, open(os.path.join(ROOT, "tb", "out", prefix + "_faults.json"), "w"), indent=1)

    # ---- pattern files
    def line(p):
        f = [p["kind"], str(p["domain"]), p["in"], p["out"]]
        # chain position 0 is next to the scan input, so it is the last bit in and the last bit out:
        # written leftmost
        return " ".join(f + p["load"] + p["unload"])

    head = "# inputs: %s\n# outputs: %s\n# chains: %s\n" % (
        " ".join(d.data_in), " ".join(d.po), " ".join(str(c["length"]) for c in d.chains))
    vec = os.path.join(ROOT, "tb", "vec")
    with gzip.open(os.path.join(vec, prefix + "_pat.txt.gz"), "wt") as f:
        f.write(head)
        for p in patterns:
            f.write(line(p) + "\n")

    # ---- a sample for the gate-level test bench: patterns of every kind and domain, and fault checks
    want = int(opt["--check"])
    sample = [i for i, p in enumerate(patterns) if p["kind"] == "R"][:1]
    for k in range(len(d.chains)):
        sample += [i for i, p in enumerate(patterns) if p["kind"] == "C" and p["domain"] == k][:max(1, (want - 1) // len(d.chains))]
    checks = []
    pick = [fi for fi, c in found.items() if c == "capture" and faults[fi][1] < 0 and fi in by_fault_pattern
            and re.match(r"^[A-Za-z_][\w.\[\]]*$", d.net_name[faults[fi][0]]) and d.net_name[faults[fi][0]] not in d.ports]
    rng2 = random.Random(7)
    rng2.shuffle(pick)
    for fi in pick[:int(opt["--fault-checks"])]:
        checks.append((fi, by_fault_pattern[fi]))
    with open(os.path.join(vec, prefix + "_pat_chk.txt"), "w") as f:
        f.write("%d %d\n" % (len(sample), len(checks)))
        for i in sample:
            f.write(line(patterns[i]) + "\n")
        for fi, i in checks:
            f.write(line(patterns[i]) + "\n")
    with open(os.path.join(vec, prefix + "_pat_faults.v"), "w") as f:
        f.write("// faults for the checks of tb/tb_scan_pat3.v, written by scripts/fault_sim.py\n")
        f.write("task fault_on(input integer k);\n    case (k)\n")
        for j, (fi, i) in enumerate(checks):
            f.write("        %d: force dut.\\%s  = 1'b%d;\n" % (j, d.net_name[faults[fi][0]], faults[fi][3]))
        f.write("        default: ;\n    endcase\nendtask\n")
        f.write("task fault_off(input integer k);\n    case (k)\n")
        for j, (fi, i) in enumerate(checks):
            f.write("        %d: release dut.\\%s ;\n" % (j, d.net_name[faults[fi][0]]))
        f.write("        default: ;\n    endcase\nendtask\n")
    print("\n%d patterns written, %d of them and %d fault checks for the gate-level test bench   [%.0f s]"
          % (len(patterns), len(sample), len(checks), time.time() - t0))


if __name__ == "__main__":
    main()
