"""Prepare a routed netlist and its SDF file for a simulation with Icarus Verilog.

  python3 scripts/sdf_netlist.py <netlist.v> <delays.sdf> <netlist-out.v> <delays-out.sdf>

Three things stand between the files of the flow and a simulation that finishes:

1. Names. The netlist is flat and keeps the hierarchy in escaped names: \\u_tx.state[0] . The
   SDF file calls the same cell u_tx\\.state\\[0\\]. The SDF reader of Icarus Verilog takes
   every dot for a level of hierarchy, escaped or not, does not find the cell and stops the
   simulator ("NULL handle passed to vpi_scan"). Dots inside names become "__" in both files.

2. Cells without a function. Three quarters of the instances are fill, decoupling, tap and
   antenna diode cells. The SDF reader walks through the list of all instances for every
   entry of the file, so they cost time and add nothing. They are left out.

3. Wire delays. The reader needs about a tenth of a second for each INTERCONNECT entry of a
   netlist of this size, which adds up to hours, and it cannot attach a wire delay to one bit
   of a bus pin of a memory macro at all. The wire delays are therefore written into the
   netlist: the pin at the far end of each wire is connected through a buffer primitive with
   the rise and fall delay of that wire. The entries are removed from the SDF file, which
   keeps the cell delays (IOPATH) and is read the usual way. The timing checks (setup, hold)
   are removed as well: this simulator does not evaluate them and warns about each. So are
   the entries of the memory macros, whose bus pins the reader cannot parse: the memories
   run with the delays of their simulation model.

A buffer primitive swallows a pulse that is shorter than its delay, as a wire delay of the
simulator would. Wires with a delay of zero get no buffer. The script stops if it cannot
place a wire delay, and it checks that no two names fall together after renaming.
"""
import re
import sys

nl_in, sdf_in, nl_out, sdf_out = sys.argv[1:5]
SEP = "__"
NO_FUNCTION = re.compile(r"sky130_(fd|ef)_sc_hd__(fill|decap|tapvpwrvgnd|diode)")


def plain(name):
    """Name as written in the netlist or in the SDF file, without escapes."""
    return name.replace("\\", "").strip()


def chosen(triple):
    """(min:typ:max) -> typ, or the largest value that is there."""
    parts = triple.strip("()").split(":")
    if len(parts) == 3 and parts[1].strip():
        return float(parts[1])
    return max([float(x) for x in parts if x.strip()] or [0.0])


# ---- the wire delays of the SDF file, by the pin at the far end
wires = {}          # (instance, pin, bit or None) -> (rise, fall, is the pin the driver?)
sdf_lines = []
n_wire = n_zero = 0
for line in open(sdf_in):
    m = re.match(r"\s*\(INTERCONNECT (\S+) (\S+) (\([^()]*\))(?: (\([^()]*\)))?\)\s*$", line)
    if not m:
        if "INTERCONNECT" in line:
            sys.exit("sdf_netlist: cannot read " + line.strip())
        if re.match(r"\s*\((VOLTAGE|TEMPERATURE) ", line):      # a::b has no typical value
            line = re.sub(r"([\d.+-]+)::", r"\1:\1:", line)
        sdf_lines.append(line)
        continue
    n_wire += 1
    rise, fall = chosen(m.group(3)), chosen(m.group(4) or m.group(3))    # one value: both edges
    if rise == 0.0 and fall == 0.0:
        n_zero += 1
        continue
    src, dst = m.group(1), m.group(2)
    # the last dot that is not escaped divides instance and pin; no such dot: a pin of the block
    cut = [i for i in range(len(dst)) if dst[i] == "." and dst[i - 1] != "\\"]
    end, at_driver = (dst, False) if cut else (src, True)
    cut = [i for i in range(len(end)) if end[i] == "." and end[i - 1] != "\\"]
    if not cut:
        sys.exit("sdf_netlist: wire between two pins of the block: " + line.strip())
    inst, pin = plain(end[:cut[-1]]), end[cut[-1] + 1:]
    b = re.fullmatch(r"(\w+)\[(\d+)\]", pin)
    key = (inst, b.group(1), int(b.group(2))) if b else (inst, pin, None)
    if key in wires:
        sys.exit("sdf_netlist: two wire delays at one pin: " + line.strip())
    wires[key] = (rise, fall, at_driver)

by_inst = {}
for (inst, pin, bit), v in wires.items():
    by_inst.setdefault(inst, {})[(pin, bit)] = v

# ---- the netlist: drop cells without a function, put a buffer in front of each pin
text = open(nl_in).read()
if "sdfw_" in text:
    sys.exit("sdf_netlist: the netlist already has nets named sdfw_")
added = []
count = {"dropped": 0, "placed": 0, "no function": 0}


def element(name):
    name = name.strip()
    return name + " " if name.startswith("\\") else name


def rewire(m):
    cell, inst, body = m.group(1), plain(m.group(2)), m.group(3)
    if cell == "module":
        return m.group(0)
    todo = by_inst.pop(inst, {})
    if NO_FUNCTION.match(cell):
        count["dropped"] += 1
        count["no function"] += len(todo)        # wires that end at an antenna diode
        return ""
    if not todo:
        return m.group(0)

    def connection(c):
        pin, expr = c.group(1), c.group(2)
        mine = {bit: v for (p, bit), v in todo.items() if p == pin}
        if not mine:
            return c.group(0)
        if expr.strip().startswith("{"):
            parts = [element(e) for e in expr.strip()[1:-1].split(",")]
            if any(re.search(r"\[\d+:\d+\]|\{", e) for e in parts):
                sys.exit("sdf_netlist: bus slice at %s.%s" % (inst, pin))
        else:
            parts = [element(expr)]
            if set(mine) - {None, 0}:
                sys.exit("sdf_netlist: %s.%s is not written bit by bit" % (inst, pin))
        for bit, (rise, fall, at_driver) in mine.items():
            k = len(parts) - 1 - (bit or 0)
            if k < 0:
                sys.exit("sdf_netlist: %s.%s has no bit %s" % (inst, pin, bit))
            new = "sdfw_%d" % len(added)
            a, b = (parts[k], new) if at_driver else (new, parts[k])
            added.append(" buf #(%.3f, %.3f) sdfb_%d (%s, %s);\n" % (rise, fall, len(added), a, b))
            parts[k] = new
            del todo[(pin, bit)]
            count["placed"] += 1
        return ".%s(%s)" % (pin, parts[0] if len(parts) == 1 and not expr.strip().startswith("{")
                            else "{" + ",\n    ".join(parts) + "}")

    body = re.sub(r"\.(\w+)\s*\(\s*([^()]*?)\s*\)", connection, body, flags=re.S)
    if todo:
        sys.exit("sdf_netlist: %s has no pin %s" % (inst, sorted(todo)[0][0]))
    return "%s%s %s(%s);" % (m.group(0)[:m.start(1) - m.start(0)], cell, m.group(2), body)


text = re.sub(r"^[ \t]*([A-Za-z_]\w*)\s+(\\\S+\s+|\w+\s*)\((.*?)\)\s*;", rewire, text, flags=re.M | re.S)
if by_inst:
    sys.exit("sdf_netlist: no instance %s in the netlist" % sorted(by_inst)[0])
# the new nets are declared behind the module header, the buffers stand at the end
head = re.search(r"^\s*module\s[^;]*;", text, re.M).end()
end = text.rindex("endmodule")
text = ("`timescale 1ns/1ps\n" + text[:head] + "\n"
        + "".join(" wire sdfw_%d;\n" % k for k in range(len(added)))
        + text[head:end] + "".join(added) + text[end:])

# ---- names with dots
names = set(re.findall(r"\\(\S+)", text))
dotted = {n for n in names if "." in n}
renamed = {n.replace(".", SEP) for n in dotted}
if len(renamed) != len(dotted) or renamed & (names - dotted):
    sys.exit("sdf_netlist: two names fall together after renaming")
if renamed & set(re.findall(r"(?<![\\\w$])[A-Za-z_][\w$]*", text)):
    sys.exit("sdf_netlist: a renamed name is the same as an unescaped one")
text = re.sub(r"\\(\S+)", lambda m: "\\" + m.group(1).replace(".", SEP), text)
open(nl_out, "w").write(text)

# ---- the SDF file: no entry without a delay, no timing checks (the simulator does not
# evaluate them and warns about each one)
out, depth, n_check = [], 0, 0
for line in sdf_lines:
    if depth == 0 and re.match(r"\s*\(TIMINGCHECK\b", line):
        n_check += 1
        depth = line.count("(") - line.count(")")
        continue
    if depth > 0:
        depth += line.count("(") - line.count(")")
        continue
    out.append(line.replace("\\.", SEP))
sdf = "".join(out)
# entry by entry: an entry without a cell delay is left out, and so is a macro whose pins are
# buses (the reader cannot parse a bus bit in an IOPATH and loses its place; the simulation
# model of the memory has delays of its own)
tail = sdf.rindex(")")
blocks = re.split(r"(?m)^ \(CELL\n", sdf[:tail])
keep, n_empty, n_bus = [blocks[0]], 0, 0
for b in blocks[1:]:
    if re.search(r"\(IOPATH [^()]*\[\d+\]", b):
        n_bus += 1
    elif "(IOPATH" not in b:
        n_empty += 1
    else:
        keep.append(" (CELL\n" + b)
sdf = "".join(keep) + sdf[tail:]
if sdf.count("(") != sdf.count(")"):
    sys.exit("sdf_netlist: the SDF file is not laid out as expected")
open(sdf_out, "w").write(sdf)

print("sdf_netlist: %d cells without a function left out, %d names with dots renamed" % (count["dropped"], len(dotted)))
print("sdf_netlist: %d wire delays: %d as buffers in the netlist, %d are zero, %d end at an antenna diode"
      % (n_wire, count["placed"], n_zero, count["no function"]))
print("sdf_netlist: left out of the SDF file: %d groups of timing checks, %d entries without a cell delay, %d macros with bus pins"
      % (n_check, n_empty, n_bus))
