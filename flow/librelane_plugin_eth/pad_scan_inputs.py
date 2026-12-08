"""Puts one delay cell in front of the scan input of flip-flops: of those given with ``--reg``,
or of every flip-flop of the design with ``--all-flops``.

The scan chain connects the output of one flip-flop straight to the scan input of the next:
no logic in between, so the hold check of every link depends only on the clock skew between
the two. The hold repair of the flow fixes these links on estimated wires. After routing, a
few links whose two flip-flops hang on different branches of a clock tree can still miss the
check by some tens of picoseconds at the fast corner, because the skew between the branches
came out larger than estimated.

With a list (``SCAN_HOLD_PADS`` in the configuration), this step is the correction for those:
the flip-flops are named from the sign-off report of the previous run, and the flow is run
again from here. With ``SCAN_HOLD_PADS`` set to ``["*"]``, every scan link gets the delay
cell: about a quarter of a nanosecond at the fast corner on top of what the hold repair
leaves, which is more than the estimate has been seen to be off, so the layout closes in one
pass. The cost is one small cell per flip-flop.

A flip-flop is named by the net on its Q output, which carries the register name of the RTL.
The delay cell sits only in front of the scan input, so no functional path sees it. It is
placed on top of the flip-flop; the detailed placement of the timing repair step that follows
moves it to a free site, and that step also routes the two new nets.
"""
import re

import click
import odb
from reader import click_odb


def _find_net(block, name):
    return block.findNet(name) or block.findNet(name.replace("[", "\\[").replace("]", "\\]"))


@click.command()
@click.option("--reg", "regs", multiple=True, help="Q net of a flip-flop whose scan input is padded")
@click.option("--all-flops", is_flag=True, help="pad the scan input of every flip-flop")
@click.option("--cell", default="sky130_fd_sc_hd__dlygate4sd1_1", help="delay cell")
@click.option("--pin", default="SCD", help="scan input pin of the flip-flops")
@click_odb
def pad(reader, regs, all_flops, cell, pin):
    block = reader.block
    master = reader.db.findMaster(cell)
    if master is None:
        raise SystemExit(f"delay cell not found: {cell}")

    def insert(flop, tag, label):
        scan_in = flop.findITerm(pin)
        source = scan_in.getNet()
        while block.findInst(f"scanpad_{tag}") is not None:
            tag += "_"
        inst = odb.dbInst.create(block, master, f"scanpad_{tag}")
        box = flop.getBBox()
        inst.setLocation(box.xMin(), box.yMin())
        inst.setPlacementStatus("PLACED")
        out = odb.dbNet.create(block, f"scanpad_{tag}_x")
        scan_in.disconnect()
        scan_in.connect(out)
        inst.findITerm("A").connect(source)
        inst.findITerm("X").connect(out)
        if label:
            print(f"{label}: {cell.split('__')[-1]} between {source.getName()} and {flop.getName()}/{pin}")

    added = 0
    if all_flops:
        flops = [i for i in block.getInsts() if i.findITerm(pin) is not None and i.findITerm(pin).getNet() is not None]
        for flop in flops:
            insert(flop, re.sub(r"\W", "_", flop.getName()), None)
        added = len(flops)
        print(f"{cell.split('__')[-1]} in front of the {pin} pin of {added} flip-flops")
    for reg in () if all_flops else regs:
        net = _find_net(block, reg)
        drivers = [t for t in net.getITerms() if t.isOutputSignal()] if net is not None else []
        if len(drivers) != 1:
            raise SystemExit(f"{reg}: no net with exactly one driver")
        flop = drivers[0].getInst()
        scan_in = flop.findITerm(pin)
        if scan_in is None or scan_in.getNet() is None:
            raise SystemExit(f"{reg}: {flop.getName()} has no connected {pin} pin")
        insert(flop, re.sub(r"\W", "_", reg), reg)
        added += 1

    # power pins of the new cells
    if added:
        block.globalConnect(False, False)
    print(f"%OL_METRIC_I design__instance__count__scan_hold_pad {added}")


if __name__ == "__main__":
    pad()
