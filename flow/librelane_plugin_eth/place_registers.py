"""Places a group of flip-flops by hand before global placement, and lets them go afterwards.

The global placement of this flow minimizes wire length and knows nothing about timing. A
register that hangs on a wide bus ends up next to the other end of the bus, wherever the few
control signals that have to make it there and back within one clock cycle come from. In
version 3 that is the two-word buffer in front of the transmitter: its 36-bit data input
pulled it to the FIFO, a millimetre away from the state machine that pops it, and the two
single-cycle paths between them (pop request, word valid) carried up to 2.6 ns of wire at the
slow corner.

With ``--box x0 y0 x1 y1`` (micrometres) and a list of ``--reg`` patterns (regular
expressions on the name of the Q net, which is the register name of the RTL), this step puts
the matching flip-flops on free sites spread evenly over the rows of the box and marks them
as fixed. Global placement then arranges the logic around them. The bits of wide registers
are interleaved (bit 0 of each, bit 1 of each, ...) with the narrow registers in the middle.

With ``--release`` the same flip-flops become ordinary placed cells again, so that the repair
steps may resize them and the legalizer may move them. That runs right after global
placement.
"""
import re

import click
import odb
from reader import click_odb


def _matching(block, regs):
    found = []
    for inst in block.getInsts():
        q = inst.findITerm("Q")
        if q is None or q.getNet() is None or inst.findITerm("CLK") is None:
            continue
        name = q.getNet().getName().replace("\\", "")
        for i, pattern in enumerate(regs):
            if re.fullmatch(pattern, name):
                found.append((i, name, inst))
                break
    return found


def _order(found):
    """Bits of wide registers side by side, narrow registers in the middle."""
    by_reg = {}
    for i, name, inst in found:
        m = re.fullmatch(r"(.*)\[(\d+)\]", name)
        by_reg.setdefault(m.group(1) if m else name, []).append((int(m.group(2)) if m else 0, name, inst))
    wide = {r: sorted(b) for r, b in by_reg.items() if len(b) >= 8}
    narrow = [x for r, b in sorted(by_reg.items()) if len(b) < 8 for x in sorted(b)]
    bits = sorted({bit for b in wide.values() for bit, _, _ in b})
    data = [x for bit in bits for r in sorted(wide) for x in wide[r] if x[0] == bit]
    half = len(data) // 2
    return [inst for _, _, inst in data[:half] + narrow + data[half:]]


@click.command()
@click.option("--reg", "regs", multiple=True, help="pattern for the Q net name of the flip-flops")
@click.option("--box", nargs=4, type=float, default=None, help="x0 y0 x1 y1 in micrometres")
@click.option("--release", is_flag=True, help="make the flip-flops movable again")
@click_odb
def place(reader, regs, box, release):
    block = reader.block
    if not regs:
        print("no registers to place by hand")
        return
    found = _matching(block, regs)
    for i, pattern in enumerate(regs):
        n = sum(1 for j, _, _ in found if j == i)
        print(f"{pattern}: {n} flip-flops")
        if n == 0:
            raise SystemExit(f"no flip-flop matches {pattern}")
    if release:
        for _, _, inst in found:
            inst.setPlacementStatus("PLACED")
        print(f"{len(found)} flip-flops released")
        return

    dbu = block.getDbUnitsPerMicron()
    x0, y0, x1, y1 = (int(round(v * dbu)) for v in box)
    flops = _order(found)
    mine = {inst.getName() for inst in flops}

    # rows inside the box, and what already sits on them (tap cells, end caps)
    rows = {}
    for row in block.getRows():
        b = row.getBBox()
        if b.yMin() >= y0 and b.yMax() <= y1 and b.xMin() <= x0 and b.xMax() >= x1:
            rows[b.yMin()] = row
    if not rows:
        raise SystemExit("no row spans the box")
    taken = {y: [] for y in rows}
    for inst in block.getInsts():
        if inst.getName() in mine or not inst.isPlaced():
            continue
        b = inst.getBBox()
        if b.xMax() <= x0 or b.xMin() >= x1:
            continue
        for y in rows:
            if b.yMin() < y + rows[y].getBBox().dy() and b.yMax() > y:
                taken[y].append((b.xMin(), b.xMax()))

    ys = sorted(rows)
    per_row = -(-len(flops) // len(ys))
    pitch = (x1 - x0) // per_row
    placed = 0
    for j, y in enumerate(ys):
        row = rows[y]
        site = row.getSite().getWidth()
        origin = row.getBBox().xMin()
        for k in range(per_row):
            if placed == len(flops):
                break
            inst = flops[placed]
            width = inst.getMaster().getWidth()
            # every other row is shifted by half a pitch, so the flip-flops do not form columns
            x = x0 + k * pitch + (pitch // 2 if j % 2 else 0)
            x = origin + ((x - origin) // site) * site
            while any(x < b and x + width > a for a, b in taken[y]):
                x += site
            if x + width > x1:
                raise SystemExit(f"row at y = {y / dbu:.2f} um is full")
            inst.setOrient(row.getOrient())
            inst.setLocation(x, y)
            inst.setPlacementStatus("FIRM")
            taken[y].append((x, x + width))
            placed += 1
    if placed != len(flops):
        raise SystemExit(f"box too small: {placed} of {len(flops)} flip-flops placed")
    print(f"{placed} flip-flops fixed on {len(ys)} rows, {per_row} to a row, "
          f"in ({box[0]:g}, {box[1]:g}) - ({box[2]:g}, {box[3]:g}) um")
    print(f"%OL_METRIC_I design__instance__count__preplaced_register {placed}")


if __name__ == "__main__":
    place()
