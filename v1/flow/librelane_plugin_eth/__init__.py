"""LibreLane plugin for the Ethernet MAC flow.

Adds one step, ``Eth.ScanInsert``, and two flows that run it right after synthesis:
``EthClassic`` (macro, pins on the die edge) and ``EthChip`` (pad ring).

LibreLane 3.0.17 has no scan step, so the step works on the synthesized netlist:

* every flip-flop becomes its scan twin (``sky130_fd_sc_hd__df*`` -> ``sdf*``, same pins
  plus ``SCD`` and ``SCE``),
* flip-flops are grouped into one chain per clock net and ordered by the name of the
  register they implement, which keeps the bits of a block next to each other,
* the chains are wired to marker cells that the RTL instantiates (``scan_hook`` in
  ``rtl/eth_util.v``).

The chain order is written to ``scan_chains.json`` in the step directory; the scan test bench
is generated from it (``scripts/scan_vectors.py``).

Found by LibreLane when this directory's parent is on PYTHONPATH (see ``flow/run.sh``).
"""
import json
import os
import re
from typing import Dict, List, Tuple

from librelane.common import Path
from librelane.flows import Flow
from librelane.flows.chip import Chip
from librelane.flows.classic import Classic
from librelane.state import DesignFormat, State
from librelane.steps import Step
from librelane.steps.step import MetricsUpdate, ViewsUpdate

INST_RX = re.compile(
    r"^  (?P<type>[A-Za-z_]\w*) (?P<name>\\\S+ |[A-Za-z_][\w$]*) \(\n(?P<pins>(?:    \.\w+\(.*\),?\n)*)  \);\n",
    re.M,
)
PIN_RX = re.compile(r"^    \.(\w+)\((.*)\),?$", re.M)
HOOK_RX = re.compile(r"(?:^|\.)u_scan_(se|ck|si|so)(?:_(\w+))?\.u_buf$")
FLOP_RX = re.compile(r"^sky130_fd_sc_hd__(e?df[a-z]+)_(\d+)$")


def natural(s: str):
    return [int(t) if t.isdigit() else t for t in re.split(r"(\d+)", s)]


class Inst:
    def __init__(self, m):
        self.span = m.span()
        self.type = m.group("type")
        self.raw_name = m.group("name")
        self.name = self.raw_name.strip().lstrip("\\")
        self.pins: Dict[str, str] = dict(
            (p, n.strip()) for p, n in PIN_RX.findall(m.group("pins"))
        )
        self.dead = False

    def text(self) -> str:
        # an escaped identifier ends at white space, so it needs a blank before ")"
        pins = ",\n".join(
            f"    .{p}({n}{' ' if n.startswith(chr(92)) else ''})" for p, n in self.pins.items()
        )
        return f"  {self.type} {self.raw_name} (\n{pins}\n  );\n"


def insert_scan(netlist: str) -> Tuple[str, dict]:
    insts = [Inst(m) for m in INST_RX.finditer(netlist)]
    if not insts:
        raise ValueError("no cell instances recognised in the netlist")

    hooks: Dict[Tuple[str, str], Inst] = {}
    for i in insts:
        m = HOOK_RX.search(i.name)
        if m:
            hooks[(m.group(1), m.group(2) or "")] = i
    if ("se", "") not in hooks:
        raise ValueError("scan-enable marker u_scan_se not found")
    se_net = hooks[("se", "")].pins["X"]
    chains = sorted(k[1] for k in hooks if k[0] == "ck")
    if not chains:
        raise ValueError("no chain markers (u_scan_ck_<n>) found")

    clock_of = {}
    for n in chains:
        for kind in ("si", "so"):
            if (kind, n) not in hooks:
                raise ValueError(f"chain {n}: marker u_scan_{kind}_{n} missing")
        clock_of[hooks[("ck", n)].pins["A"]] = n

    # which nets are used where (to clean up tie cells left without a load)
    loads: Dict[str, int] = {}
    for i in insts:
        for p, n in i.pins.items():
            loads[n] = loads.get(n, 0) + 1

    members: Dict[str, List[Inst]] = {n: [] for n in chains}
    skipped = []
    for i in insts:
        m = FLOP_RX.match(i.type)
        if not m:
            continue
        ck = i.pins.get("CLK")
        if ck is None or ck not in clock_of:
            skipped.append({"name": i.name, "type": i.type, "clock": ck or i.pins.get("CLK_N")})
            continue
        members[clock_of[ck]].append(i)

    new_wires = []
    report = {"scan_enable_net": se_net, "chains": [], "not_scanned": skipped}
    for n in chains:
        flops = members[n]
        if not flops:
            raise ValueError(f"chain {n}: no flip-flops on clock net {hooks[('ck', n)].pins['A']}")

        def key(i: Inst):
            return natural((i.pins.get("Q") or i.pins.get("Q_N") or i.name).lstrip("\\"))

        flops.sort(key=key)
        prev = hooks[("si", n)].pins["X"]
        order = []
        for k, f in enumerate(flops):
            q = f.pins.get("Q", "")
            if q == "":
                q = f"_scan_{n}_{k}_"
                new_wires.append(q)
                f.pins["Q"] = q
            kind = FLOP_RX.match(f.type).group(1)
            reset = "0" if "RESET_B" in f.pins and "SET_B" not in f.pins else (
                "1" if "SET_B" in f.pins and "RESET_B" not in f.pins else "x")
            order.append({"name": f.name, "q": q.lstrip("\\").strip(), "cell": kind, "reset": reset})
            f.type = f.type.replace("sky130_fd_sc_hd__", "sky130_fd_sc_hd__s", 1)
            f.pins["SCD"] = prev
            f.pins["SCE"] = se_net
            prev = q
        so = hooks[("so", n)]
        old = so.pins["A"]
        so.pins["A"] = prev
        loads[old] -= 1
        if loads[old] == 0:   # a tie cell that only fed the marker
            for i in insts:
                if i.type.startswith("sky130_fd_sc_hd__conb") and old in i.pins.values():
                    others = [v for p, v in i.pins.items() if v != old and loads.get(v, 0) > 1]
                    if not others:
                        i.dead = True
        hooks[("ck", n)].dead = True
        report["chains"].append({
            "name": n,
            "clock_net": hooks[("ck", n)].pins["A"].lstrip("\\").strip(),
            "scan_in_net": hooks[("si", n)].pins["X"].lstrip("\\").strip(),
            "length": len(order),
            "order": order,
        })

    out = []
    pos = 0
    first = True
    for i in insts:
        out.append(netlist[pos:i.span[0]])
        if first:
            out.extend(f"  wire {w};\n" for w in new_wires)
            first = False
        if not i.dead:
            out.append(i.text())
        pos = i.span[1]
    out.append(netlist[pos:])
    return "".join(out), report


@Step.factory.register()
class ScanInsert(Step):
    """
    Replaces every flip-flop of the synthesized netlist with its scan equivalent and
    stitches one scan chain per clock, attached to the ``scan_hook`` markers in the RTL.
    """

    id = "Eth.ScanInsert"
    name = "Scan Chain Insertion"
    long_name = "Scan Chain Insertion (netlist level)"

    inputs = [DesignFormat.NETLIST]
    outputs = [DesignFormat.NETLIST]

    def run(self, state_in: State, **kwargs) -> Tuple[ViewsUpdate, MetricsUpdate]:
        src = str(state_in[DesignFormat.NETLIST])
        netlist, report = insert_scan(open(src, encoding="utf8").read())
        target = os.path.join(self.step_dir, f"{self.config['DESIGN_NAME']}.nl.v")
        with open(target, "w", encoding="utf8") as f:
            f.write(netlist)
        with open(os.path.join(self.step_dir, "scan_chains.json"), "w", encoding="utf8") as f:
            json.dump(report, f, indent=1)
        total = sum(c["length"] for c in report["chains"])
        for c in report["chains"]:
            print(f"chain {c['name']}: {c['length']} flip-flops on {c['clock_net']}")
        print(f"not scanned: {len(report['not_scanned'])}")
        return {DesignFormat.NETLIST: Path(target)}, {
            "design__scan_chain__count": len(report["chains"]),
            "design__scan_flop__count": total,
            "design__unscanned_flop__count": len(report["not_scanned"]),
        }


@Flow.factory.register()
class EthClassic(Classic):
    """The Classic flow with scan insertion after synthesis."""

    Substitutions = [("+Yosys.Synthesis", ScanInsert)]


@Flow.factory.register()
class EthChip(Chip):
    """The Chip flow (pad ring) with scan insertion after synthesis.

    The four KLayout finishing steps that Chip adds need PDK scripts the sky130 PDK does not
    ship (KLAYOUT_ANTENNA_RUNSET, KLAYOUT_SEALRING_SCRIPT, KLAYOUT_FILLER_SCRIPT,
    KLAYOUT_DENSITY_RUNSET are unset), so they would only skip themselves with a warning.
    They and their two checkers are taken out; antennas are still checked by
    OpenROAD.CheckAntennas. Nothing in this flow draws a seal ring or metal fill.
    """

    Substitutions = [
        ("+Yosys.Synthesis", ScanInsert),
        ("KLayout.Antenna", None),
        ("Checker.KLayoutAntenna", None),
        ("KLayout.SealRing", None),
        ("KLayout.Filler", None),
        ("KLayout.Density", None),
        ("Checker.KLayoutDensity", None),
    ]


if __name__ == "__main__":
    import sys

    text, rep = insert_scan(open(sys.argv[1], encoding="utf8").read())
    open(sys.argv[2], "w", encoding="utf8").write(text)
    print(json.dumps({c["name"]: c["length"] for c in rep["chains"]}), len(rep["not_scanned"]))
