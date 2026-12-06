"""Collapses long chains of single-fanout buffers left behind by timing repair.

With a large setup margin the rebuffering of OpenROAD's timing repair now and then leaves a
chain of minimum-size buffers, each driving only the next one, in the middle of a path. In
run p3e of version 3 sixteen of them sat in the pause timer and cost 2.5 ns at the slow corner.
A chain like that helps neither setup nor slew. Hold checks that needed its delay are repaired
again, with hold buffers, after global routing.

The script looks for chains of ``rebuffer*`` cells in which every cell but the last drives
exactly one pin, the input of the next cell. If a chain has at least ``--min-length`` cells,
the last cell is connected to the net in front of the chain and the others are deleted.
"""
import click
import odb
from reader import click_odb


def _pins(block, name):
    a = x = None
    for term in block.findInst(name).getITerms():
        if term.isInputSignal():
            a = term
        elif term.isOutputSignal():
            x = term
    return a, x


@click.command()
@click.option("--min-length", default=4, type=int, help="shortest chain that is collapsed")
@click_odb
def collapse(reader, min_length):
    block = reader.block
    names = [i.getName() for i in block.getInsts() if i.getName().startswith("rebuffer")]

    # feeder[n]: the rebuffer cell that drives n and nothing else
    feeder = {}
    for name in names:
        a, _ = _pins(block, name)
        net = a.getNet() if a is not None else None
        if net is None or net.getITermCount() != 2 or net.getBTermCount() != 0:
            continue
        for term in net.getITerms():
            if term.isOutputSignal() and term.getInst().getName().startswith("rebuffer"):
                feeder[name] = term.getInst().getName()

    feeds_next = set(feeder.values())
    removed = chains = 0
    for last in [n for n in names if n not in feeds_next and n in feeder]:
        chain = []                      # cells in front of `last`, nearest first
        cur = last
        while cur in feeder:
            cur = feeder[cur]
            chain.append(cur)
        if len(chain) + 1 < min_length:
            continue
        head_in, _ = _pins(block, chain[-1])
        source = head_in.getNet().getName()
        doomed = []                     # (cell name, name of its output net)
        for name in chain:
            _, x = _pins(block, name)
            doomed.append((name, x.getNet().getName()))
        last_in, _ = _pins(block, last)
        last_in.disconnect()
        last_in.connect(block.findNet(source))
        for name, out_net in doomed:
            odb.dbInst.destroy(block.findInst(name))
            odb.dbNet.destroy(block.findNet(out_net))
            removed += 1
        chains += 1
        print(f"{last}: removed {len(doomed)} buffers in front, now driven by {source}")
    print(f"{chains} chains collapsed, {removed} buffers removed")
    print(f"%OL_METRIC_I design__instance__count__removed_chain_buffer {removed}")


if __name__ == "__main__":
    collapse()
