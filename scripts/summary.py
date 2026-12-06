"""Print the sign-off numbers of a finished flow run:  python3 scripts/summary.py flow/runs/<tag>

Reads final/metrics.json: worst setup and hold slack per corner, slew / capacitance / fan-out
violations, DRC, LVS, antenna, cell counts, area, power. With --md the output is a markdown table.
"""
import json
import sys

run = sys.argv[1]
md = "--md" in sys.argv
m = json.load(open(run + "/final/metrics.json"))

corners = sorted({k.split("corner:")[1] for k in m if "corner:" in k},
                 key=lambda c: (("tt" not in c) + 2 * ("ff" in c), c))


def g(key, c=None):
    return m.get(key + ("__corner:" + c if c else ""))


def fmt(v):
    if v is None:
        return "-"
    if isinstance(v, float):
        return "%.3f" % v
    return str(v)


rows = []
for c in corners:
    rows.append((c, g("timing__setup__ws", c), g("timing__hold__ws", c),
                 g("timing__setup_vio__count", c), g("timing__hold_vio__count", c),
                 g("design__max_slew_violation__count", c), g("design__max_cap_violation__count", c),
                 g("design__max_fanout_violation__count", c)))
head = ("corner", "setup ws", "hold ws", "setup vio", "hold vio", "slew", "cap", "fanout")
if md:
    print("| " + " | ".join(head) + " |")
    print("|" + "---|" * len(head))
    for r in rows:
        print("| " + " | ".join(fmt(x) for x in r) + " |")
else:
    print("%-22s %9s %9s %9s %9s %6s %6s %6s" % head)
    for r in rows:
        print("%-22s %9s %9s %9s %9s %6s %6s %6s" % tuple(fmt(x) for x in r))

keys = [
    ("die area um2", "design__die__area"), ("core area um2", "design__core__area"),
    ("instance area um2", "design__instance__area"),
    ("std cell area um2", "design__instance__area__stdcell"),
    ("macro area um2", "design__instance__area__macros"),
    ("utilisation", "design__instance__utilization"),
    ("std cell utilisation", "design__instance__utilization__stdcell"),
    ("instances", "design__instance__count"), ("std cells", "design__instance__count__stdcell"),
    ("macros", "design__instance__count__macros"),
    ("flip-flops", "design__instance__count__class:sequential_cell"),
    ("timing repair buffers", "design__instance__count__class:timing_repair_buffer"),
    ("clock buffers", "design__instance__count__class:clock_buffer"),
    ("clock inverters", "design__instance__count__class:clock_inverter"),
    ("wire length um", "route__wirelength"), ("vias", "route__vias"),
    ("route DRC", "route__drc_errors"),
    ("Magic DRC", "magic__drc_error__count"), ("KLayout DRC", "klayout__drc_error__count"),
    ("LVS errors", "design__lvs_error__count"), ("LVS device diff", "design__lvs_device_difference__count"),
    ("LVS net diff", "design__lvs_net_difference__count"),
    ("XOR differences", "design__xor_difference__count"),
    ("antenna nets", "antenna__violating__nets"), ("antenna pins", "antenna__violating__pins"),
    ("illegal overlaps", "magic__illegal_overlap__count"),
    ("unannotated nets", "timing__unannotated_net__count"),
    ("power W (tt)", "power__total"),
    ("IR drop worst V", "design_powergrid__drop__worst__net:VPWR__corner:nom_tt_025C_1v80"),
]
print()
for name, k in keys:
    if k in m:
        print(("| %s | %s |" if md else "%-24s %s") % (name, fmt(m[k])))
