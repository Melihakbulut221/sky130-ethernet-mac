"""Rebuilds the buffer trees of the reset nets of the fast clock domains as balanced trees.

Design repair buffers a net with many loads by walking along its route: the result is a
chain with a few loads hanging off every buffer, not a tree. For a data net that hardly
matters. A synchronized reset has to reach every flip-flop of its domain within one clock
cycle of the synchronizer (recovery check), and at 125 MHz a chain does not make it: one run
of version 2 had 22 buffers, 8.1 ns at the slow corner, between the reset synchronizer and
the last of 93 flip-flops.

For each net given with ``--net`` the script

* follows the net through the buffers that design repair inserted (``fanout*``, ``wire*``,
  ``load_slew*``, ``max_cap*``, ``max_length*``) and collects the pins behind them,
* deletes those buffers,
* groups the pins by position (the area is cut in half along its longer side until a group
  has at most ``--fanout`` pins), puts one buffer in the middle of every group, and repeats
  that with the new buffers until a single one is left, which is connected to the net.

All paths through the tree have the same number of buffers. The new cells are legalized by
the detailed placement that follows.
"""
import re

import click
import odb
from reader import click_odb

REPAIR_RX = re.compile(r"^(fanout|wire|load_slew|max_cap|max_length)\d+$")


def _groups(pins, limit):
    """pins: list of (inst, pin, x, y). Cuts along the longer side until every group fits."""
    if len(pins) <= limit:
        return [pins]
    xs = [p[2] for p in pins]
    ys = [p[3] for p in pins]
    axis = 2 if max(xs) - min(xs) >= max(ys) - min(ys) else 3
    ordered = sorted(pins, key=lambda p: (p[axis], p[5 - axis], p[0]))
    half = len(ordered) // 2
    return _groups(ordered[:half], limit) + _groups(ordered[half:], limit)


@click.command()
@click.option("--net", "nets", multiple=True, required=True, help="reset net to rebuild")
@click.option("--fanout", default=8, type=int, help="most pins on one buffer")
@click.option("--leaf-cell", default="sky130_fd_sc_hd__buf_4", help="buffer that drives flip-flops")
@click.option("--trunk-cell", default="sky130_fd_sc_hd__buf_8", help="buffer that drives buffers")
@click_odb
def balance(reader, nets, fanout, leaf_cell, trunk_cell):
    block = reader.block
    leaf_master = reader.db.findMaster(leaf_cell)
    trunk_master = reader.db.findMaster(trunk_cell)
    if leaf_master is None or trunk_master is None:
        raise SystemExit(f"buffer cell not found: {leaf_cell} / {trunk_cell}")

    total_removed = total_added = 0
    for root in nets:
        if block.findNet(root) is None:
            print(f"{root}: no such net, skipped")
            continue

        # walk the old tree: names only, the objects do not survive the edits below
        pins, old_bufs, old_nets = [], [], []
        todo = [root]
        while todo:
            net = block.findNet(todo.pop())
            for term in net.getITerms():
                if not term.isInputSignal():
                    continue
                inst = term.getInst()
                name = inst.getName()
                if REPAIR_RX.match(name):
                    out = [t for t in inst.getITerms() if t.isOutputSignal()]
                    old_bufs.append(name)
                    if out and out[0].getNet() is not None:
                        old_nets.append(out[0].getNet().getName())
                        todo.append(out[0].getNet().getName())
                else:
                    box = inst.getBBox()
                    pins.append((name, term.getMTerm().getName(),
                                 (box.xMin() + box.xMax()) // 2, (box.yMin() + box.yMax()) // 2))
        if len(pins) < 2:
            print(f"{root}: {len(pins)} pins, left alone")
            continue

        for name, pin, _, _ in pins:
            block.findInst(name).findITerm(pin).disconnect()
        for name in old_bufs:
            odb.dbInst.destroy(block.findInst(name))
        for name in old_nets:
            odb.dbNet.destroy(block.findNet(name))
        total_removed += len(old_bufs)

        tag = re.sub(r"\W", "_", root)
        level = 0
        added = 0
        sinks = pins
        while True:
            groups = _groups(sinks, fanout) if len(sinks) > fanout else [sinks]
            last = len(groups) == 1
            master = leaf_master if level == 0 else trunk_master
            nxt = []
            for k, group in enumerate(groups):
                name = f"rsttree_{tag}_{level}_{k}"
                inst = odb.dbInst.create(block, master, name)
                x = sum(p[2] for p in group) // len(group)
                y = sum(p[3] for p in group) // len(group)
                inst.setLocation(x - master.getWidth() // 2, y - master.getHeight() // 2)
                inst.setPlacementStatus("PLACED")
                out = odb.dbNet.create(block, name + "_x")
                inst.findITerm("X").connect(out)
                for sink, pin, _, _ in group:
                    block.findInst(sink).findITerm(pin).connect(out)
                nxt.append((name, "A", x, y))
                added += 1
            if last:
                block.findInst(nxt[0][0]).findITerm("A").connect(block.findNet(root))
                break
            sinks = nxt
            level += 1
        total_added += added
        print(f"{root}: {len(pins)} pins, {len(old_bufs)} repair buffers removed, "
              f"{added} buffers in {level + 1} levels")

    # power pins of the new cells
    block.globalConnect(False, False)
    print(f"%OL_METRIC_I design__instance__count__reset_tree_buffer {total_added}")
    print(f"%OL_METRIC_I design__instance__count__removed_reset_repair_buffer {total_removed}")


if __name__ == "__main__":
    balance()
