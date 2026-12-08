"""LibreLane plugin for the Ethernet MAC flow.

Adds the step ``Eth.ScanInsert`` and two flows that run it right after synthesis:
``EthClassic`` (macro, pins on the die edge) and ``EthChip`` (pad ring).

The flows also replace the two design-repair steps by versions that may not use delay cells
(``Eth.RepairDesignPostGPL``, ``Eth.RepairDesignPostGRT``). OpenROAD builds fan-out trees
from the weakest buffer it is allowed to use, and in sky130_fd_sc_hd that is a delay gate
(dlygate4sd3_1, about 0.6 ns typical and 1.4 ns at the slow corner per stage); hundreds of
them in the data paths cost several nanoseconds of setup slack. The delay cells stay
available to the timing-repair steps, which need them to fix hold violations; those steps
(``Eth.ResizerTimingPostCTS``, ``Eth.ResizerTimingPostGRT``) only lose the largest ones.

LibreLane 3.0.17 has no scan step, so the step works on the synthesized netlist:

* every flip-flop becomes its scan twin (``sky130_fd_sc_hd__df*`` -> ``sdf*``, same pins
  plus ``SCD`` and ``SCE``),
* flip-flops are grouped into one chain per clock net and ordered by the name of the
  register they implement, which keeps the bits of a block next to each other,
* the chains are wired to marker cells that the RTL instantiates (``scan_hook`` in
  ``rtl/eth_util.v``).

``Eth.RemoveRxClockDelay`` runs right after clock tree synthesis and takes the padding out of
the clock branch of the receive pin flip-flops again.

``Eth.BalanceResetTrees`` runs right after the first design repair and replaces the buffer
chains that the repair leaves on the reset nets of the 125 MHz domains by balanced trees
(``balance_reset_trees.py``). ``Eth.CollapseBufferChains`` runs after the post-CTS timing
repair and deletes chains of single-fanout buffers (``collapse_buffer_chains.py``).

``Eth.PadScanInputs`` runs before the post-routing-estimate timing repair and puts a delay
cell in front of the scan inputs listed in ``SCAN_HOLD_PADS``, or in front of all of them with
``["*"]``: hold margin for the scan-chain links beyond what the repair leaves on estimated
wires (``pad_scan_inputs.py``).

``Eth.PlaceRegisters`` and ``Eth.ReleaseRegisters`` (macro flow only) fix the flip-flops named
by ``PREPLACED_REGS`` inside ``PREPLACED_BOX`` for the two global placements and let them go
afterwards (``place_registers.py``): a register that has to sit next to another one for
timing, where the wire-length-driven placement would put it somewhere else.

The chain order is written to ``scan_chains.json`` in the step directory; the scan test bench
is generated from it (``scripts/scan_vectors.py``).

Found by LibreLane when this directory's parent is on PYTHONPATH (see ``flow/run.sh``).
"""
import json
import os
import re
from decimal import Decimal
from typing import Dict, List, Optional, Tuple

from librelane.common import Path
from librelane.config import Variable
from librelane.flows import Flow
from librelane.flows.chip import Chip
from librelane.flows.classic import Classic
from librelane.state import DesignFormat, State
from librelane.steps import Step
from librelane.steps.odb import ManualGlobalPlacement, OdbpyStep
from librelane.steps.openroad import (
    RepairDesignPostGPL,
    RepairDesignPostGRT,
    ResizerTimingPostCTS,
    ResizerTimingPostGRT,
)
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


DELAY_CELLS = [
    "sky130_fd_sc_hd__dlygate4sd1_1", "sky130_fd_sc_hd__dlygate4sd2_1", "sky130_fd_sc_hd__dlygate4sd3_1",
    "sky130_fd_sc_hd__dlymetal6s2s_1", "sky130_fd_sc_hd__dlymetal6s4s_1", "sky130_fd_sc_hd__dlymetal6s6s_1",
    "sky130_fd_sc_hd__clkdlybuf4s15_1", "sky130_fd_sc_hd__clkdlybuf4s15_2",
    "sky130_fd_sc_hd__clkdlybuf4s18_1", "sky130_fd_sc_hd__clkdlybuf4s18_2",
    "sky130_fd_sc_hd__clkdlybuf4s25_1", "sky130_fd_sc_hd__clkdlybuf4s25_2",
    "sky130_fd_sc_hd__clkdlybuf4s50_1", "sky130_fd_sc_hd__clkdlybuf4s50_2",
]


class _NoDelayCells:
    """Mix-in: adds the delay cells to the step's don't-use list."""

    def prepare_env(self, env: dict, state: State) -> dict:
        env = super().prepare_env(env, state)
        env["_PNR_EXCLUDED_CELLS"] = (env.get("_PNR_EXCLUDED_CELLS", "") + " " + " ".join(DELAY_CELLS)).strip()
        return env


@Step.factory.register()
class EthRepairDesignPostGPL(_NoDelayCells, RepairDesignPostGPL):
    """Design repair after global placement, without delay cells as buffers."""

    id = "Eth.RepairDesignPostGPL"
    name = "Repair Design (Post-Global Placement, no delay cells)"


@Step.factory.register()
class EthRepairDesignPostGRT(_NoDelayCells, RepairDesignPostGRT):
    """Design repair after global routing, without delay cells as buffers."""

    id = "Eth.RepairDesignPostGRT"
    name = "Repair Design (Post-Global Routing, no delay cells)"


# The hold repair takes the buffer with the most delay per area, which is the largest delay gate
# (dlygate4sd3_1: 0.5 ns typical, 1.2 to 1.7 ns at the slow corner). One of them on the output
# of a flip-flop that also starts a long path costs that path more than a nanosecond of setup
# slack after routing. Without the coarse cells the repair works in steps of a third of that.
COARSE_DELAY_CELLS = [
    "sky130_fd_sc_hd__dlygate4sd2_1", "sky130_fd_sc_hd__dlygate4sd3_1",
    "sky130_fd_sc_hd__dlymetal6s4s_1", "sky130_fd_sc_hd__dlymetal6s6s_1",
    "sky130_fd_sc_hd__clkdlybuf4s25_1", "sky130_fd_sc_hd__clkdlybuf4s25_2",
    "sky130_fd_sc_hd__clkdlybuf4s50_1", "sky130_fd_sc_hd__clkdlybuf4s50_2",
]


class _NoCoarseDelayCells:
    """Mix-in: adds the large delay cells to the step's don't-use list."""

    def prepare_env(self, env: dict, state: State) -> dict:
        env = super().prepare_env(env, state)
        env["_PNR_EXCLUDED_CELLS"] = (
            env.get("_PNR_EXCLUDED_CELLS", "") + " " + " ".join(COARSE_DELAY_CELLS)
        ).strip()
        return env


@Step.factory.register()
class EthResizerTimingPostCTS(_NoCoarseDelayCells, ResizerTimingPostCTS):
    """Timing repair after clock tree synthesis, without the large delay cells."""

    id = "Eth.ResizerTimingPostCTS"
    name = "Resizer Timing Optimizations (Post-Clock Tree Synthesis, fine delay cells)"


@Step.factory.register()
class EthResizerTimingPostGRT(_NoCoarseDelayCells, ResizerTimingPostGRT):
    """Timing repair after global routing, without the large delay cells."""

    id = "Eth.ResizerTimingPostGRT"
    name = "Resizer Timing Optimizations (Post-Global Routing, fine delay cells)"


@Step.factory.register()
class RemoveRxClockDelay(OdbpyStep):
    """
    Removes the delay buffers that clock tree synthesis inserts in the clock branch of the
    receive pin stage (see ``remove_delaybufs.py``).
    """

    id = "Eth.RemoveRxClockDelay"
    name = "Remove Delay Buffers from the Receive Pin Clock"

    def get_script_path(self) -> str:
        return os.path.join(os.path.dirname(__file__), "remove_delaybufs.py")

    def get_command(self) -> List[str]:
        return super().get_command() + ["--clock", "gmii_rx_clk"]


@Step.factory.register()
class CollapseBufferChains(OdbpyStep):
    """
    Deletes chains of single-fanout buffers that timing repair leaves in the middle of a path
    (see collapse_buffer_chains.py).
    """

    id = "Eth.CollapseBufferChains"
    name = "Collapse Chains of Single-Fanout Buffers"

    def get_script_path(self) -> str:
        return os.path.join(os.path.dirname(__file__), "collapse_buffer_chains.py")


@Step.factory.register()
class BalanceResetTrees(OdbpyStep):
    """
    Replaces the buffer chains that design repair builds on the reset nets of the 125 MHz
    domains by balanced trees (see balance_reset_trees.py).
    """

    id = "Eth.BalanceResetTrees"
    name = "Balanced Buffer Trees on the Fast Reset Nets"

    NETS = ["rst_tx_n", "rst_rx_n", "rst_txf_n", "rst_rxf_n"]

    def get_script_path(self) -> str:
        return os.path.join(os.path.dirname(__file__), "balance_reset_trees.py")

    def get_command(self) -> List[str]:
        cmd = super().get_command()
        for net in self.NETS:
            cmd += ["--net", net]
        return cmd


@Step.factory.register()
class PadScanInputs(OdbpyStep):
    """
    Puts a delay cell in front of the scan input of the flip-flops listed in SCAN_HOLD_PADS,
    or of every flip-flop when the list is ["*"] (see pad_scan_inputs.py).
    """

    id = "Eth.PadScanInputs"
    name = "Delay Cells on Scan Inputs"

    config_vars = list(OdbpyStep.config_vars) + [
        Variable(
            "SCAN_HOLD_PADS",
            Optional[List[str]],
            'Q nets of the flip-flops that get a delay cell in front of their scan input; ["*"] for all.',
            default=None,
        ),
    ]

    def get_script_path(self) -> str:
        return os.path.join(os.path.dirname(__file__), "pad_scan_inputs.py")

    def get_command(self) -> List[str]:
        cmd = super().get_command()
        regs = self.config["SCAN_HOLD_PADS"] or []
        if list(regs) == ["*"]:
            return cmd + ["--all-flops"]
        for reg in regs:
            cmd += ["--reg", reg]
        return cmd


_PREPLACED_VARS = [
    Variable(
        "PREPLACED_REGS",
        Optional[List[str]],
        "Patterns (regular expressions on the Q net name) of the flip-flops that are placed by hand "
        "before global placement.",
        default=None,
    ),
    Variable(
        "PREPLACED_BOX",
        Optional[List[Decimal]],
        "The box these flip-flops are spread over: x0, y0, x1, y1.",
        default=None,
        units="µm",
    ),
]


@Step.factory.register()
class PlaceRegisters(OdbpyStep):
    """
    Fixes the flip-flops named by PREPLACED_REGS on sites inside PREPLACED_BOX before global
    placement (see place_registers.py). Does nothing when the list is not set.
    """

    id = "Eth.PlaceRegisters"
    name = "Hand Placement of Timing-Critical Registers"

    config_vars = list(OdbpyStep.config_vars) + _PREPLACED_VARS

    def get_script_path(self) -> str:
        return os.path.join(os.path.dirname(__file__), "place_registers.py")

    def get_command(self) -> List[str]:
        cmd = super().get_command()
        for reg in self.config["PREPLACED_REGS"] or []:
            cmd += ["--reg", reg]
        if self.config["PREPLACED_BOX"]:
            cmd += ["--box"] + [str(v) for v in self.config["PREPLACED_BOX"]]
        return cmd


@Step.factory.register()
class ReleaseRegisters(PlaceRegisters):
    """Makes the flip-flops of Eth.PlaceRegisters movable again, right after global placement."""

    id = "Eth.ReleaseRegisters"
    name = "Release of the Hand-Placed Registers"

    def get_command(self) -> List[str]:
        return super().get_command() + ["--release"]


# MANUAL_GLOBAL_PLACEMENTS (the SRAM output buffers, flow/place_obuf.py) is applied a second
# time right after global placement: the stock flow applies it only after the design repair,
# which would then see these buffers far from their pins and buffer the nets once more.
SUBSTITUTIONS = [
    ("+Yosys.Synthesis", ScanInsert),
    ("+OpenROAD.GlobalPlacement", ManualGlobalPlacement),
    ("+OpenROAD.CTS", RemoveRxClockDelay),
    ("OpenROAD.RepairDesignPostGPL", EthRepairDesignPostGPL),
    ("+Eth.RepairDesignPostGPL", BalanceResetTrees),
    ("OpenROAD.RepairDesignPostGRT", EthRepairDesignPostGRT),
    ("OpenROAD.ResizerTimingPostCTS", EthResizerTimingPostCTS),
    ("+Eth.ResizerTimingPostCTS", CollapseBufferChains),
    ("OpenROAD.ResizerTimingPostGRT", EthResizerTimingPostGRT),
    ("-Eth.ResizerTimingPostGRT", PadScanInputs),
]

# The macro flow also places a few registers by hand: fixed before the first global placement,
# released after the second (the one that knows the pins).
SUBSTITUTIONS_MACRO = SUBSTITUTIONS + [
    ("-OpenROAD.GlobalPlacementSkipIO", PlaceRegisters),
    ("+OpenROAD.GlobalPlacement", ReleaseRegisters),
]


@Flow.factory.register()
class EthClassic(Classic):
    """The Classic flow with scan insertion after synthesis and repair without delay cells."""

    Substitutions = SUBSTITUTIONS_MACRO


@Flow.factory.register()
class EthChip(Chip):
    """The Chip flow (pad ring) with scan insertion after synthesis and repair without delay cells."""

    Substitutions = SUBSTITUTIONS


if __name__ == "__main__":
    import sys

    text, rep = insert_scan(open(sys.argv[1], encoding="utf8").read())
    open(sys.argv[2], "w", encoding="utf8").write(text)
    print(json.dumps({c["name"]: c["length"] for c in rep["chains"]}), len(rep["not_scanned"]))
