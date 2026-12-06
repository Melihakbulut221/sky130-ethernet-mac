"""Removes the delay buffers that clock tree synthesis puts in front of the receive pin stage.

TritonCTS balances the latency of all branches of a clock. The flip-flops that sample the GMII
receive pins (rx_io) sit on a branch of their own, and the balancer pads it with a chain of
``delaybuf_*`` cells until it is as long as the tree of the receive logic. That is the opposite
of what the pin stage needs: the pins leave a 2 ns window, and every extra buffer in the capture
clock has to be matched by one in the data delay line, whose delay spreads by a factor of three
between the fast and the slow corner.

The script reconnects the root buffer of that branch (``clkbuf_regs_<n>_<clock>``) to the net in
front of the chain and deletes the chain.
"""
import re

import click
import odb
from reader import click_odb


@click.command()
@click.option("--clock", "clocks", multiple=True, required=True, help="clock net (port) name")
@click_odb
def remove(reader, clocks):
    block = reader.block
    names = [inst.getName() for inst in block.getInsts()]
    removed = 0
    for clock in clocks:
        root_rx = re.compile(r"^clkbuf_regs_\d+_%s$" % re.escape(clock))
        for root in [n for n in names if root_rx.match(n)]:
            pin = block.findInst(root).findITerm("A")
            chain = []          # (buffer name, name of its output net)
            net = pin.getNet()
            while True:
                # only a chain that feeds nothing else may go
                if net.getITermCount() != 2 or net.getBTermCount() != 0:
                    break
                driver = None
                for term in net.getITerms():
                    if term.isOutputSignal():
                        driver = term.getInst().getName()
                if driver is None or not driver.startswith("delaybuf_"):
                    break
                chain.append((driver, net.getName()))
                net = block.findInst(driver).findITerm("A").getNet()
            if not chain:
                print(f"{root}: no delay buffers in front")
                continue
            source = net.getName()
            pin.disconnect()
            pin.connect(block.findNet(source))
            for buf, out_net in chain:
                inst = block.findInst(buf)
                print(f"{root}: removed {buf} ({inst.getMaster().getName()})")
                odb.dbInst.destroy(inst)
                odb.dbNet.destroy(block.findNet(out_net))
                removed += 1
            print(f"{root}: now driven by {source}")
    print(f"%OL_METRIC_I design__instance__count__removed_clock_delay_buffer {removed}")


if __name__ == "__main__":
    remove()
